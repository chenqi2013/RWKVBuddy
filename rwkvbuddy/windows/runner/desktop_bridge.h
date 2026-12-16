#pragma once
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>
#include <shellapi.h>
#include <netlistmgr.h>
#include <pdh.h>
#include <algorithm>
#include <map>
#include <vector>

class DesktopBridge {
  using Value = flutter::EncodableValue;
  HWND window_;
  flutter::MethodChannel<Value> channel_;
  WINDOWPLACEMENT placement_{};
  LONG_PTR style_ = 0;
  PDH_HQUERY query_ = nullptr;
  PDH_HCOUNTER cpu_ = nullptr, gpu_ = nullptr, npu_ = nullptr;

  // Windows exposes one counter per process and engine. Sum each engine's
  // processes and show the busiest engine, leaving absent counters unknown.
  static int Engine(PDH_HCOUNTER counter) {
    if (!counter) return -1;
    DWORD bytes = 0, count = 0;
    PdhGetFormattedCounterArrayW(counter, PDH_FMT_DOUBLE, &bytes, &count, nullptr);
    if (!bytes || bytes > 16 * 1024 * 1024) return -1;
    std::vector<BYTE> storage(bytes);
    auto items = reinterpret_cast<PDH_FMT_COUNTERVALUE_ITEM_W*>(storage.data());
    if (PdhGetFormattedCounterArrayW(counter, PDH_FMT_DOUBLE, &bytes, &count, items) != ERROR_SUCCESS)
      return -1;
    std::map<std::wstring, double> totals;
    double peak = -1;
    for (DWORD i = 0; i < count; ++i) {
      if (items[i].FmtValue.CStatus > 1) continue;
      std::wstring name(items[i].szName);
      auto luid = name.find(L"luid_");
      auto& sum = totals[luid == std::wstring::npos ? name : name.substr(luid)];
      sum += items[i].FmtValue.doubleValue;
      peak = std::max(peak, sum);
    }
    return static_cast<int>(std::min(100.0, peak));
  }

  Value Load() {
    if (!query_ && PdhOpenQueryW(nullptr, 0, &query_) == ERROR_SUCCESS) {
      PdhAddEnglishCounterW(query_, L"\\Processor(_Total)\\% Processor Time", 0, &cpu_);
      PdhAddEnglishCounterW(query_, L"\\GPU Engine(*)\\Utilization Percentage", 0, &gpu_);
      PdhAddEnglishCounterW(query_, L"\\NPU Engine(*)\\Utilization Percentage", 0, &npu_);
    }
    flutter::EncodableMap stats;
    if (query_ && PdhCollectQueryData(query_) == ERROR_SUCCESS) {
      PDH_FMT_COUNTERVALUE value{};
      if (cpu_ && PdhGetFormattedCounterValue(cpu_, PDH_FMT_LONG, nullptr, &value) == ERROR_SUCCESS)
        stats[Value("CPU")] = Value(static_cast<int>(value.longValue));
      stats[Value("GPU")] = Value(Engine(gpu_));
      stats[Value("NPU")] = Value(Engine(npu_));
    }
    MEMORYSTATUSEX mem{};
    mem.dwLength = sizeof(mem);
    if (GlobalMemoryStatusEx(&mem)) {
      stats[Value("RAM")] = Value(static_cast<int>(mem.dwMemoryLoad));
      stats[Value("GB")] = Value(static_cast<int>((mem.ullTotalPhys + (1ULL << 29)) >> 30));
    }
    // Use Windows' existing connectivity status without probing a cloud endpoint.
    INetworkListManager* network = nullptr;
    if (SUCCEEDED(CoCreateInstance(CLSID_NetworkListManager, nullptr,
                                   CLSCTX_ALL, IID_PPV_ARGS(&network)))) {
      VARIANT_BOOL online = VARIANT_FALSE;
      if (SUCCEEDED(network->get_IsConnectedToInternet(&online))) {
        stats[Value("Internet")] = Value(online == VARIANT_TRUE ? 1 : 0);
      }
      network->Release();
    }
    return Value(stats);
  }

  void Fullscreen(bool enabled) {
    if (enabled == (style_ != 0)) return;
    if (enabled) {
      placement_.length = sizeof(placement_);
      MONITORINFO monitor{};
      monitor.cbSize = sizeof(monitor);
      if (!GetWindowPlacement(window_, &placement_) ||
          !GetMonitorInfo(MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST), &monitor)) return;
      style_ = GetWindowLongPtr(window_, GWL_STYLE);
      SetWindowLongPtr(window_, GWL_STYLE, style_ & ~static_cast<LONG_PTR>(WS_OVERLAPPEDWINDOW));
      const auto& r = monitor.rcMonitor;
      SetWindowPos(window_, HWND_TOP, r.left, r.top, r.right - r.left, r.bottom - r.top,
                   SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
    } else {
      SetWindowLongPtr(window_, GWL_STYLE, style_);
      style_ = 0;
      SetWindowPlacement(window_, &placement_);
      SetWindowPos(window_, nullptr, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_FRAMECHANGED);
    }
  }

 public:
  DesktopBridge(HWND window, flutter::BinaryMessenger* messenger)
      : window_(window), channel_(messenger, "buddy/desktop", &flutter::StandardMethodCodec::GetInstance()) {
    DragAcceptFiles(window, TRUE);
    channel_.SetMethodCallHandler([this](const auto& call, auto result) {
      if (call.method_name() == "fullscreen" && call.arguments() &&
          std::holds_alternative<bool>(*call.arguments())) {
        Fullscreen(std::get<bool>(*call.arguments()));
        result->Success(Value(style_ != 0));
      } else if (call.method_name() == "load") {
        result->Success(Load());
      } else {
        result->NotImplemented();
      }
    });
  }

  ~DesktopBridge() {
    channel_.SetMethodCallHandler(nullptr);
    if (query_) PdhCloseQuery(query_);
  }

  void Drop(HDROP drop) {
    flutter::EncodableList files;
    const UINT count = std::min(21u, DragQueryFileW(drop, 0xffffffff, nullptr, 0));
    for (UINT i = 0; i < count; ++i) {
      const UINT length = DragQueryFileW(drop, i, nullptr, 0);
      if (!length || length > 32767) continue;
      std::vector<wchar_t> path(length + 1);
      if (!DragQueryFileW(drop, i, path.data(), length + 1)) continue;
      const int size = WideCharToMultiByte(CP_UTF8, 0, path.data(), length, nullptr, 0, nullptr, nullptr);
      std::string utf8(size, '\0');
      WideCharToMultiByte(CP_UTF8, 0, path.data(), length, utf8.data(), size, nullptr, nullptr);
      files.emplace_back(utf8);
    }
    DragFinish(drop);
    channel_.InvokeMethod("drop", std::make_unique<Value>(files));
  }
};
