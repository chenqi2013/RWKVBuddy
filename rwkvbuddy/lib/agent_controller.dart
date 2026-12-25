import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'inference_routing.dart';
import 'cloud_providers.dart';
import 'agent_templates.dart';

export 'agent_templates.dart' show Json;

const htmlCharacterLimits = [8000, 12000, 16000, 24000];
const defaultHtmlMaxCharacters = 8000;
const htmlLengthPolicyVersion = 2;

// Public reference rates checked on 2026-12-17. Use the off-peak, cache-miss
// rates explicitly; this is a comparison baseline, not the connected API bill.
// https://api-docs.deepseek.com/quick_start/pricing/
const defaultUsageComparison = <String, dynamic>{
  'name': 'DeepSeek Flash（非高峰、未缓存）',
  'inputPerMillion': 0.15,
  'outputPerMillion': 0.60,
  'selfHosted': false,
  'pricingCheckedOn': '2026-12-17',
};

// Reference snapshots, USD per million. Match exact API model IDs only.
Json? officialReferencePrice(String model) {
  switch (model.trim().toLowerCase()) {
    case '':
    case 'deepseek-flash':
    case 'deepseek-v4-flash':
    case 'deepseek-v4-flash-vision-exp':
      return {...defaultUsageComparison};
    case 'deepseek-v4-pro':
      return {
        ...defaultUsageComparison,
        'name': 'DeepSeek V4 Pro（非高峰、未缓存）',
        'inputPerMillion': 0.66,
        'outputPerMillion': 1.98,
      };
    // https://developers.openai.com/api/docs/models/gpt-4.1-mini
    case 'gpt-4.1-mini':
    case 'gpt-4.1-mini-2025-04-14':
      return {
        ...defaultUsageComparison,
        'name': 'GPT-4.1 mini (standard, uncached)',
        'inputPerMillion': 0.40,
        'outputPerMillion': 1.60,
      };
    default:
      return null;
  }
}

Json resolveUsageComparison(Json value) {
  final input = value['inputPerMillion'];
  final output = value['outputPerMillion'];
  if (input is num &&
      input.isFinite &&
      input >= 0 &&
      output is num &&
      output.isFinite &&
      output >= 0) {
    return {...value};
  }
  return {...defaultUsageComparison};
}

// The login Keychain supports local macOS builds without a provisioning profile.
const connectionStorage = FlutterSecureStorage(
  mOptions: MacOsOptions(useDataProtectionKeyChain: false),
);

String statusLabel(String? status) =>
    const {
      'running': '进行中',
      'waiting_dependency': '等待交接',
      'waiting_model': '等待模型',
      'waiting_tool': '等待工具',
      'submitted': '已提交',
      'verified': '已复核',
      'failed': '失败',
      'cancelled': '已停止',
      'pending': '待确认',
      'queued': '排队中',
      'blocked': '无法继续',
      'completed': '已完成',
      'partial': '部分完成',
      'interrupted': '已中断',
    }[status] ??
    '待开始';

Json get creativeTeam => {
  'name': '创作与研发团队',
  'members': [
    {'id': 'strategy', 'name': '策划', 'prompt': '分析目标、用户和约束，提出方案方向与执行步骤。'},
    {'id': 'copywriter', 'name': '文案', 'prompt': '根据用户目标和已有讨论，撰写清晰、具体、可使用的内容。'},
    {'id': 'designer', 'name': '设计', 'prompt': '提出视觉、交互和信息呈现建议，说明设计依据与交付要求。'},
    {
      'id': 'developer',
      'name': '研发',
      'prompt': '评估技术可行性、实现步骤和风险，明确已核实与待验证的部分。',
    },
  ],
};

class AgentController extends ChangeNotifier {
  AgentController({bool autoConnect = true, this.serviceEnvironment}) {
    if (autoConnect) unawaited(connect());
  }
  final Map<String, String>? serviceEnvironment;
  Process? _process;
  bool _disposed = false;
  bool _connecting = false;
  Future<void> _preferencesWrite = Future<void>.value();
  String _preferencesError = '';
  int _defaultConnectionVersion = 0;
  bool connected = false;
  Timer? _modelPoll;
  String _monitoredModel = '';
  String? _checkingModel;
  int _modelRevision = 0;
  String modelApiState = 'unknown';
  String modelApiDetail = '';
  DateTime? lastModelSuccess;
  Json backendState = {'status': 'idle', 'message': '尚未部署本机推理'};
  bool backendOperation = false;
  bool get usesManagedBackend =>
      mode == 'rwkv' && taskConfig['managedGufo'] == true;

  String _modelKey(Json value) => jsonEncode([
    value['baseUrl'],
    value['protocol'],
    value['model'],
    value['inferenceMode'],
    value['localModelId'],
    value['managedGufo'],
    value['apiKey'],
    value['headers'],
    value['accessId'],
    value['accessSecret'],
  ]);

  String get modelConnectionLabel {
    if (!connected) return '执行服务未连接';
    if (mode == 'local') return '本地演示就绪';
    if (usesManagedBackend && backendState['status'] != 'ready') {
      return backendState['status'] == 'loading' ? '模型正在加载' : '本机推理未就绪';
    }
    if (usesManagedBackend &&
        backendState['status'] == 'ready' &&
        modelApiState != 'failed')
      return '本机模型已加载';
    if (taskConfig['localModelId'] != null || usesLocalModel) {
      if (localModelState['status'] == 'ready' &&
          localModelState['modelId'] == taskConfig['localModelId'])
        return '本地模型已加载';
      return localModelState['status'] == 'loading' ? '模型正在加载' : '本地模型未就绪';
    }
    return switch (modelApiState) {
      'checking' => '正在检查模型 API',
      'failed' => '模型 API 不可用',
      'reachable' => 'API 可达，推理待验证',
      'verified' => '最近推理成功',
      _ => '模型 API 待检查',
    };
  }

  bool get modelConnectionVerified =>
      connected &&
      (mode == 'local' ||
          ((taskConfig['localModelId'] != null || usesLocalModel)
              ? localModelState['status'] == 'ready' &&
                    localModelState['modelId'] == taskConfig['localModelId']
              : usesManagedBackend
              ? backendState['status'] == 'ready' && modelApiState != 'failed'
              : modelApiState == 'verified'));

  String get modelConnectionDetail => !connected
      ? '本地执行服务尚未连接，不能据此判断模型是否可用。'
      : mode == 'local'
      ? '当前是本地演示模式，不调用模型。'
      : usesManagedBackend
      ? modelApiState == 'failed' && backendState['status'] == 'ready'
            ? modelApiDetail
            : backendState['message'] as String? ?? '请在部署本机推理中启动模型。'
      : taskConfig['localModelId'] != null || usesLocalModel
      ? localModelState['message'] as String? ?? '请先加载本地模型。'
      : '${modelApiDetail.isEmpty ? '点击检查当前模型 API。' : modelApiDetail}\n模型列表可达不代表推理一定可用。${lastModelSuccess != null ? '\n最近推理成功：${lastModelSuccess!.toLocal()}' : ''}';

  void _setModelFailure(String detail) {
    _modelRevision++;
    modelApiState = 'failed';
    modelApiDetail = detail;
    lastModelSuccess = null;
  }

  void _setModelSuccess() {
    _modelRevision++;
    modelApiState = 'verified';
    modelApiDetail = '当前模型连接已实际返回推理结果；状态记录最近一次成功，不代表持续可用。';
    lastModelSuccess = DateTime.now();
  }

  void _applyModelProbe(Json result, bool generate) {
    if (!generate && result['listUnavailable'] == true) {
      if (modelApiState != 'failed') {
        modelApiState = lastModelSuccess == null ? 'unknown' : 'verified';
        modelApiDetail = result['summary'] as String? ?? '无法获取模型列表';
      }
    } else if (result['ok'] != true) {
      _setModelFailure(result['summary'] as String? ?? '模型连接检查失败');
    } else if (generate) {
      _setModelSuccess();
    } else {
      final models = result['models'] as List? ?? [];
      final selected = taskConfig['model'] as String? ?? '';
      if (models.isEmpty ||
          (selected.isNotEmpty && !models.contains(selected))) {
        _setModelFailure(
          models.isEmpty ? '服务未列出可用模型，请先加载模型。' : '模型列表未包含所选模型，请检查加载状态和模型名称。',
        );
      } else {
        modelApiState = lastModelSuccess == null ? 'reachable' : 'verified';
        modelApiDetail =
            '模型列表可达，已找到${selected.isEmpty ? '可用模型' : '所选模型'}；生成能力需实际推理验证。';
      }
    }
  }

  String? _standbyKey, _standbyStatus, _standbyCheck;
  String get localStandbyStatus {
    if (!connected || !localProfile(config)) return '未就绪';
    if (config['localModelId'] != null) {
      if (localModelState['modelId'] != config['localModelId']) return '未就绪';
      return localModelState['status'] == 'ready'
          ? '就绪'
          : localModelState['status'] == 'loading'
          ? '加载中'
          : '未就绪';
    }
    if (config['managedGufo'] == true) {
      return backendState['status'] == 'ready'
          ? '就绪'
          : backendState['status'] == 'loading'
          ? '加载中'
          : '未就绪';
    }
    return _standbyKey == _modelKey(config)
        ? _standbyStatus ?? '未就绪'
        : '本地状态未检测';
  }

  Future<void> _checkStandby() async {
    if (!localProfile(config) ||
        config['localModelId'] != null ||
        config['managedGufo'] == true ||
        _process == null) {
      return;
    }
    final key = _modelKey(config);
    if (_standbyCheck == key) return;
    _standbyCheck = key;
    try {
      final result = await testConnection({...config});
      if (_disposed ||
          !connected ||
          inferenceRoute != 'cloud' ||
          key != _modelKey(config)) {
        return;
      }
      _standbyKey = key;
      _standbyStatus =
          result['ok'] == true &&
              (result['models'] as List? ?? []).contains(config['model'])
          ? 'API 可达，推理待验证'
          : '未就绪';
      update();
    } finally {
      if (_standbyCheck == key) _standbyCheck = null;
    }
  }

  Future<void> refreshModelConnection() async {
    if (inferenceRoute == 'cloud' &&
        connected &&
        mode == 'rwkv' &&
        !_disposed) {
      unawaited(_checkStandby());
    }
    if (inferenceRoute != 'cloud' &&
        (connectionExecutionLocation(config) != 'edge' ||
            (inferenceRoute == 'edge' && !localProfile(config)))) {
      _setModelFailure('请先为端侧选择本机或局域网的模型连接');
      update();
      return;
    }
    if (_disposed ||
        !connected ||
        mode != 'rwkv' ||
        usesLocalModel ||
        taskConfig['localModelId'] != null)
      return;
    if (usesManagedBackend && backendState['status'] != 'ready') return;
    final key = _modelKey(taskConfig);
    if (_checkingModel == key) return;
    _checkingModel = key;
    if (modelApiState == 'unknown') modelApiState = 'checking';
    update();
    try {
      await testConnection({...taskConfig});
    } finally {
      if (_checkingModel == key) _checkingModel = null;
      update();
    }
  }

  bool historyLoading = false;
  int _historyVersion = 0;
  final _secureStorage = connectionStorage;
  final Map<String, Completer<Json>> _requests = {};
  List<Json> connections = [];
  String activeConnectionId = '';
  bool inputsChanged = false;
  bool busy = false;
  bool groupChat = false;
  String uiLanguage = 'zh', responseLanguage = 'auto';
  bool privateData = false, exhibition = false, switchingExhibition = false;
  bool autoLoadLocal = true;
  Json policies = {}, prices = {}, projects = {}, inspections = {};
  String projectRoot = '', network = 'unknown', banner = '';
  bool recovered = false,
      takingOver = false,
      probing = false,
      _lostInterface = false,
      _recoverCloud = false;
  String? retryRole, revision;
  bool pageOnly = false;
  Json get projectSettings => Json.from(projects[projectRoot] ?? {});
  String get comparisonModel => '${cloudConnection?['model'] ?? ''}'.trim();
  String get _comparisonKey => jsonEncode([cloudConnectionId, comparisonModel]);
  Json get referencePrice => Json.from(usageComparison);

  void _loadComparison() {
    // Migrate legacy connection-only prices once, before any model change.
    final legacy = prices.remove(cloudConnectionId);
    if (legacy is Map) prices.putIfAbsent(_comparisonKey, () => legacy);
    usageComparison = Json.from(
      prices[_comparisonKey] ??
          officialReferencePrice(comparisonModel) ??
          {'name': comparisonModel},
    );
  }

  bool get showBanner => policies['banner'] != false;
  bool get isolatedPreview =>
      inferenceRoute == 'edge' ||
      offline ||
      privateData ||
      run?['privateData'] == true ||
      protectedReason.isNotEmpty ||
      [
        ...turns,
        if (run != null) run!,
      ].any((r) => r['routing']?['mode'] == 'edge' || r['privateData'] == true);
  bool get offline => network == 'offline';
  bool localProfile(Json p) =>
      p['localModelId'] != null ||
      [
        'localhost',
        '127.0.0.1',
        '::1',
      ].contains(Uri.tryParse('${p['baseUrl']}')?.host);
  String get protectedReason {
    final paths = [
      workspace,
      ...selectedFiles,
      projectRoot,
      if (useFolder) toolFolder,
    ];
    String norm(String s) =>
        s.replaceAll('\\', '/').toLowerCase().replaceFirst(RegExp(r'/+$'), '');
    for (final root in (policies['folders'] as List? ?? []).cast<String>()) {
      if (paths.any(
        (p) => norm(p) == norm(root) || norm(p).startsWith('${norm(root)}/'),
      ))
        return '隐私目录，仅本机处理';
    }
    if (projectRoot.isNotEmpty && projectSettings['authorized'] != true)
      return '项目尚未授权外发';
    return '';
  }

  void networkChange(String next) {
    if (_disposed || next == network) return;
    final wasOffline = offline;
    network = next;
    if (offline) {
      recovered = false;
      banner = '网络不可用，已由本机接管。未就绪的步骤将保留待处理。';
      _recoverCloud = inferenceRoute != 'edge';
      setInferenceRoute('edge', automatic: true);
    } else if (wasOffline) {
      _recoverCloud = false;
      recovered = true;
      banner = '网络已恢复，仍在本机处理。';
    }
    update();
  }

  String _probeKey = '', _cloudHealth = 'unknown';
  DateTime? _lastHealth;
  int _networkEpoch = 0;
  static String cloudHealth(Json result, String model) {
    if (result['listUnavailable'] == true) return 'unlisted';
    if (result['ok'] != true) return 'unavailable';
    if (model.isEmpty || !(result['models'] as List? ?? []).contains(model))
      return 'missing';
    return (result['latencyMs'] ?? 0) > 650 ? 'weak' : 'online';
  }

  Future<void> probeNetwork() async {
    if (probing || _disposed || !connected) return;
    probing = true;
    final route = inferenceRoute;
    final epoch = _networkEpoch;
    try {
      final interfaces = await NetworkInterface.list(includeLinkLocal: false);
      if (epoch != _networkEpoch || _disposed) return;
      if (interfaces.isEmpty) {
        _lostInterface = true;
        networkChange('offline');
        return;
      }
      final url = Uri.tryParse('${networkProfile?['baseUrl']}');
      if (route != inferenceRoute) return;
      // Automatic fallback may test TCP reachability, never replay work or send credentials.
      // An explicit device-only lock suppresses even these probes.
      if ((route == 'edge' && !_recoverCloud) ||
          url == null ||
          url.host.isEmpty) {
        if (!offline || _lostInterface) networkChange('local');
        _lostInterface = false;
        return;
      }
      final sw = Stopwatch()..start();
      final socket = await Socket.connect(
        url.host,
        url.port,
        timeout: const Duration(seconds: 2),
      );
      socket.destroy();
      if (epoch != _networkEpoch || _disposed || inferenceRoute != route)
        return;
      if (route == 'edge') {
        if (_recoverCloud) networkChange('local');
        return;
      }
      // An authenticated model-list check never sends user content or triggers generation.
      final profile = networkProfile;
      if (profile == null) return;
      final key = _modelKey(profile);
      if (_probeKey != key ||
          _lastHealth == null ||
          DateTime.now().difference(_lastHealth!).inSeconds >= 30) {
        final check = await testConnection({
          ...profile,
          'executionLocation': 'cloud',
        }, healthOnly: true);
        if (epoch != _networkEpoch ||
            _disposed ||
            inferenceRoute != route ||
            networkProfile == null ||
            key != _modelKey(networkProfile!))
          return;
        _lastHealth = DateTime.now();
        _probeKey = key;
        _cloudHealth = cloudHealth(check, profile['model'] ?? '');
      }
      networkChange(
        _cloudHealth == 'online' && sw.elapsedMilliseconds > 650
            ? 'weak'
            : _cloudHealth,
      );
    } on SocketException {
      if (epoch == _networkEpoch &&
          inferenceRoute == route &&
          (route != 'edge' || _recoverCloud)) {
        networkChange('offline');
      }
    } finally {
      probing = false;
    }
  }

  // OCR requires the selected model and only starts after the user sends.
  bool _readyToSend(String path) =>
      const {'待 OCR', '已就绪'}.contains(inspections[path]?['state']);
  void inspectFile(String path) {
    if (_process == null || !connected) return;
    final id = 'file-${DateTime.now().microsecondsSinceEpoch}-$path';
    inspections[path] = {'requestId': id, 'state': '解析中'};
    send({
      'type': 'attachment.inspect',
      'requestId': id,
      'path': path,
      if (mediaMode && _photo(path)) 'mediaImage': true,
    });
    update();
  }

  void resumeOnDevice() {
    if (busy || run?['takeoverPending'] != true || run?['status'] != 'pending')
      return;
    setInferenceRoute('edge');
    useStatistics = useFolder = useMcp = false;
    takingOver = true;
    try {
      replay(run!);
    } finally {
      takingOver = false;
    }
  }

  void replay(Json turn, {String? role}) {
    if (busy) return;
    retryRole = role;
    revision = turn['id'];
    if (turn['team'] is Map) {
      team = Json.from(turn['team']);
      groupChat = true;
    } else {
      groupChat = false;
    }
    persona = turn['persona'] as Json?;
    mediaOptions = Json.from(turn['media'] ?? defaultMedia);
    selectedFiles = List<String>.from(turn['selectedFiles'] ?? []);
    sourceMode = turn['sourceMode'] ?? 'text';
    workspace = turn['workspace'] ?? '';
    inputsChanged = false;
    start(turn['question']);
    retryRole = revision = null;
  }

  String concierge = 'off';
  void Function()? _restoreExhibition;
  void _rememberExhibitionSettings() {
    // Demo visitors may select a different provider or import a role. Keep a
    // private snapshot in memory only, never in the temporary run directory.
    final profiles = connections.map((item) => Json.from(item)).toList();
    final originalConfig = Json.from(config);
    final originalExperts = List<Json>.of(expertLibrary);
    final originalTemplates = List<Json>.of(installedTemplates);
    final originalTeam = Json.from(team);
    final originalRoute = inferenceRoute,
        originalMode = mode,
        active = activeConnectionId,
        cloud = cloudConnectionId,
        image = cloudImageId;
    final language = uiLanguage,
        response = responseLanguage,
        folder = toolFolder,
        url = toolUrl;
    final worker = workerConnectionId,
        pages = htmlPageCount,
        limit = htmlMaxCharacters;
    final web = delegateToRwkv,
        bind = htmlBindData,
        autoload = autoLoadLocal,
        prices = Json.from(usageComparison);
    final savedProfiles = Json.from(mcpProfiles),
        savedProjects = Json.from(projects),
        savedPolicies = Json.from(policies),
        savedPrices = Json.from(this.prices),
        savedRoot = projectRoot;
    _restoreExhibition = () {
      mcpProfiles = exhibition ? {} : Json.from(savedProfiles);
      projects = exhibition ? {} : Json.from(savedProjects);
      projectRoot = exhibition ? '' : savedRoot;
      policies = Json.from(savedPolicies);
      this.prices = Json.from(savedPrices);
      connections = profiles.map((item) => Json.from(item)).toList();
      config = Json.from(originalConfig);
      expertLibrary = List<Json>.of(originalExperts);
      installedTemplates = List<Json>.of(originalTemplates);
      team = Json.from(originalTeam);
      inferenceRoute = originalRoute;
      mode = originalMode;
      activeConnectionId = active;
      cloudConnectionId = cloud;
      cloudImageId = image;
      uiLanguage = language;
      responseLanguage = response;
      toolFolder = exhibition ? '' : folder;
      toolUrl = exhibition ? '' : url;
      workerConnectionId = worker;
      htmlPageCount = pages;
      htmlMaxCharacters = limit;
      delegateToRwkv = web;
      htmlBindData = bind;
      autoLoadLocal = autoload;
      usageComparison = Json.from(prices);
    };
  }

  void setLanguage(String value, {bool response = false}) {
    if (!['zh', 'en', 'es', 'fr', 'ru', if (response) 'auto'].contains(value))
      return;
    if (response) {
      responseLanguage = value;
    } else {
      uiLanguage = value;
    }
    update();
    unawaited(savePreferences());
  }

  Future<bool> exhibitionSession(String action) async {
    if (busy || switchingExhibition || !connected) return false;
    switchingExhibition = true;
    update();
    final id = 'expo-${DateTime.now().microsecondsSinceEpoch}';
    final pending = Completer<Json>();
    _requests[id] = pending;
    try {
      send({'type': 'exhibition', 'requestId': id, 'action': action});
      final result = await pending.future.timeout(const Duration(seconds: 15));
      if (result['enabled'] is! bool)
        throw StateError(result['summary'] ?? '演示状态切换失败');
      final changed = exhibition != result['enabled'];
      if (changed && !exhibition) _rememberExhibitionSettings();
      exhibition = result['enabled'] == true;
      if (changed || result['error'] == null) {
        _restoreExhibition?.call();
        if (!exhibition) _restoreExhibition = null;
        _historyVersion++;
        history = _maps(result['runs']);
        historyLoading = false;
        toolToken = '';
        newTask();
      }
      if (result['error'] != null) throw StateError(result['error'] as String);
      return true;
    } catch (e) {
      error = e.toString();
      return false;
    } finally {
      _requests.remove(id);
      switchingExhibition = false;
      update();
    }
  }

  bool delegateToRwkv = false;
  String inferenceRoute = 'edge';
  String cloudConnectionId = 'rwkv-cloud-shenzhen';
  String cloudImageId = '';
  Json? get cloudImage => connections
      .where(
        (p) =>
            p['id'] == cloudImageId &&
            isImageConnection(p) &&
            connectionExecutionLocation(p) == 'cloud',
      )
      .firstOrNull;
  bool get imageOnly =>
      cloudImage != null && (cloudConnection?['apiKey'] ?? '').isEmpty;
  Json? get networkProfile => imageOnly ? cloudImage : cloudConnection;
  bool get localChatWithCloudImages => inferenceRoute == 'hybrid' && imageOnly;
  Json? get cloudConnection => connections
      .where((p) => p['id'] == cloudConnectionId && !isImageConnection(p))
      .firstOrNull;
  Json get taskConfig => inferenceRoute == 'cloud'
      ? imageOnly
            ? cloudImage!
            : cloudConnection ?? {...cloudRoutingPreset}
      : config;
  Json? get htmlConnection => inferenceRoute == 'cloud'
      ? cloudConnection == null
            ? null
            : {...cloudConnection!, 'htmlTransport': 'openai-chat'}
      : workerConnection ??
            (mode == 'rwkv' &&
                    config['localModelId'] == null &&
                    (config['model'] as String? ?? '').isNotEmpty &&
                    config['protocol'] == 'chat'
                ? {...config, 'htmlTransport': 'openai-chat'}
                : null);
  Json get routingCommand => {
    'mode': localChatWithCloudImages ? 'edge' : inferenceRoute,
    'deviceOnly': true,
    'privacyRoots': policies['folders'] ?? [],
    'sensitiveWords': policies['words'] ?? [],
    'threshold': policies['threshold'] ?? 3,
    if (protectedReason.isNotEmpty) 'lockReason': protectedReason,
    if (inferenceRoute != 'edge') ...{
      'checkNetwork': true,
      'privateData': privateData || run?['privateData'] == true,
      'inputNames': [workspace, ...selectedFiles],
    },
    'edge': config,
    if (cloudConnection != null && !localChatWithCloudImages)
      'cloud': {...cloudConnection!, 'executionLocation': 'cloud'},
    if (inferenceRoute == 'cloud' && workerConnection != null)
      'edgeHtml': workerConnection,
    if (inferenceRoute != 'cloud' && htmlConnection != null)
      'edgeHtml': htmlConnection,
  };
  void setInferenceRoute(String value, {bool automatic = false}) {
    if (!['edge', 'cloud', 'hybrid'].contains(value) ||
        (offline && value == 'cloud')) {
      return;
    }
    _networkEpoch++;
    _lastHealth = null;
    if (!automatic) _recoverCloud = false;
    if (value == 'edge') {
      if (!automatic && network != 'offline') network = 'local';
      useMcp = false;
      if (_process != null && connected) {
        send({'type': 'probes.cancelExternal'});
      }
      if (busy &&
          (run?['routing']?['mode'] ?? inferenceRoute) != 'edge' &&
          !takingOver) {
        takingOver = true;
        send({
          'type': 'takeover',
          'reason': offline ? '网络中断，保留进度，转至本地' : '已停止外部请求，转至本地',
        });
      }
    } else if (busy) {
      notice = '算力切换从下一轮生效';
    }
    if (value != 'edge') {
      recovered = false;
      banner = '';
    }
    if (value == 'cloud' && (privateData || run?['privateData'] == true)) {
      error = '敏感会话仅允许端侧处理，请新建会话后再切换云端';
      update();
      return;
    }
    inferenceRoute = value;
    if (value == 'cloud' && (cloudConnection != null || cloudImage != null))
      mode = 'rwkv';
    update();
    unawaited(savePreferences());
  }

  void setCloudConnection(String id) {
    if (busy) return;
    if (connections.any((p) => p['id'] == id && isImageConnection(p))) return;
    cloudConnectionId = id;
    _loadComparison();
    update();
    unawaited(savePreferences());
  }

  void selectCloudImage(String id) {
    if (busy || !connections.any((p) => p['id'] == id && isImageConnection(p)))
      return;
    cloudImageId = id;
    update();
    unawaited(savePreferences());
  }

  Future<void> installCloudConnection([Json? profile]) async {
    final existing = connections
        .where((p) => p['id'] == cloudRoutingPreset['id'])
        .firstOrNull;
    if (profile == null && existing != null) return;
    await saveConnection({
      ...cloudRoutingPreset,
      ...?existing,
      ...?profile,
    }, activate: false);
  }

  int htmlPageCount = 1;
  int htmlMaxCharacters = defaultHtmlMaxCharacters;
  bool htmlBindData = true;

  void setHtmlBindData(bool value) {
    if (busy) return;
    htmlBindData = value;
    update();
    unawaited(savePreferences());
  }

  static int _resolveHtmlMaxCharacters(dynamic value) =>
      value is num && htmlCharacterLimits.contains(value)
      ? value.toInt()
      : defaultHtmlMaxCharacters;

  void setHtmlMaxCharacters(int value) {
    if (busy) return;
    htmlMaxCharacters = _resolveHtmlMaxCharacters(value);
    update();
    unawaited(savePreferences());
  }

  static int _resolveHtmlPageCount(dynamic value) =>
      value is num &&
          value.isFinite &&
          value >= 1 &&
          value <= 5 &&
          value == value.truncateToDouble()
      ? value.toInt()
      : 1;

  void setHtmlPageCount(int value) {
    if (busy) return;
    htmlPageCount = _resolveHtmlPageCount(value);
    update();
    unawaited(savePreferences());
  }

  String workerConnectionId = '';
  Json? get workerConnection {
    for (final profile in connections) {
      if (profile['id'] == workerConnectionId) return profile;
    }
    return null;
  }

  void configureWorker(bool enabled, String id) {
    if (busy) return;
    delegateToRwkv = enabled;
    workerConnectionId = id;
    update();
    unawaited(savePreferences());
  }

  Future<void> detectWorker() async {
    if (!connected || busy) throw StateError('请先连接执行服务并等待当前任务结束');
    final id = 'worker-${DateTime.now().microsecondsSinceEpoch}';
    final pending = Completer<Json>();
    _requests[id] = pending;
    send({'type': 'worker.detect', 'requestId': id});
    try {
      final result = await pending.future.timeout(const Duration(seconds: 20));
      if (result['ok'] != true)
        throw StateError(result['summary'] as String? ?? '检测失败');
      final profile = Map<String, dynamic>.from(result['profile'] as Map);
      await saveConnection(profile, activate: false);
      configureWorker(true, profile['id'] as String);
    } finally {
      _requests.remove(id);
    }
  }

  Json usageComparison = {...defaultUsageComparison};

  void setUsageComparison(Json value) {
    usageComparison = resolveUsageComparison(value);
    prices[_comparisonKey] = usageComparison;
    update();
    unawaited(savePreferences());
  }

  List<Json> expertLibrary = [];
  List<Json> installedTemplates = [];
  Json? persona;
  bool get mediaMode => !groupChat && persona?['id'] == 'hub_media_0';
  bool get textImageMode => mediaMode && selectedFiles.isEmpty;

  bool get hasPhotoReferences =>
      mediaMode && selectedFiles.isNotEmpty && selectedFiles.every(_photo);
  bool get hasVideoReference =>
      mediaMode && selectedFiles.length == 1 && _video(selectedFiles.single);
  bool get hasMediaReferences => hasPhotoReferences || hasVideoReference;
  bool get cloudMediaMode =>
      (textImageMode || hasMediaReferences) && mediaOptions['cloud'] == true;
  bool get hasCloudArtwork =>
      run?['media']?['cloud'] == true &&
      pendingFiles.isEmpty &&
      !inputsChanged &&
      (run?['deliverables'] as List? ?? []).any(
        (f) => f['name'] == '创意主图.png' && f['imported'] != true,
      );

  bool usePreviousImage(String question) =>
      hasCloudArtwork &&
      (mediaMode ? mediaOptions['fromOriginal'] != true : true) &&
      (hasMediaReferences || requestsImageEdit(question));

  bool wantsCloudImage(String question) {
    if (mediaMode) return cloudMediaMode;
    if (inferenceRoute == 'edge' ||
        cloudImage == null ||
        groupChat ||
        persona != null ||
        useMcp ||
        useStatistics ||
        useFolder ||
        workspace.isNotEmpty ||
        selectedFiles.isNotEmpty)
      return false;
    return requestsImage(question) || usePreviousImage(question);
  }

  void _startCloudImage(String question, bool uploadConfirmed) {
    final image = cloudImage;
    final previous = usePreviousImage(question);
    final edit = hasPhotoReferences || previous;
    final video = hasVideoReference && !previous;
    if (inferenceRoute == 'edge' || offline) {
      error = '当前仅允许本机处理，请先切换到智能混合或全云端';
    } else if (image == null || (image['apiKey'] ?? '').isEmpty) {
      error = '请在模型服务 → 云端 API 中选择生图模型并填写 API Key';
    } else if (video && mediaModel == null) {
      error = '视频生图请先配置支持图片的本机 Qwen4 连接（127.0.0.1 或 localhost）';
    } else if (edit && !uploadConfirmed) {
      error = '请在输入框重新提交并确认上传参考图';
    } else {
      busy = true;
      error = notice = '';
      final profile = {
        ...image,
        'executionLocation': 'cloud',
        'modelType': 'image',
      };
      send({
        'type': 'run',
        'mode': 'rwkv',
        if (mediaMode) 'persona': persona,
        'media': {
          'cloud': true,
          'kind': video
              ? 'video'
              : edit
              ? 'image'
              : 'text',
          if (previous) 'previous': true,
          if (mediaMode) 'size': mediaOptions['size'] ?? 'auto',
        },
        if (edit) 'confirmImageUpload': true,
        if (pendingFiles.isNotEmpty) 'newMediaInput': true,
        'question': question.trim(),
        'workspace': '',
        'sourceMode': hasMediaReferences ? 'files' : 'text',
        'selectedFiles': hasMediaReferences
            ? List.of(selectedFiles)
            : <String>[],
        if (runId.isNotEmpty) 'parentRunId': runId,
        if (revision != null) 'revision': revision,
        if (exhibition) 'exhibition': true,
        if (projectRoot.isNotEmpty)
          'project': {'root': projectRoot, ...projectSettings},
        'reuseInputs': false,
        'config': profile,
        'routing': {
          'mode': 'cloud',
          'deviceOnly': true,
          if (video) 'edge': mediaModel,
          'cloud': profile,
          'privacyRoots': policies['folders'] ?? [],
          'sensitiveWords': policies['words'] ?? [],
        },
      });
      if (error.isEmpty) {
        inputsChanged = false;
        pendingFiles = [];
        mediaOptions.remove('fromOriginal');
      }
    }
    update();
  }

  void useTextImage() {
    if (busy || !mediaMode) return;
    inspections.clear();
    selectedFiles = [];
    pendingFiles = [];
    sourceMode = 'text';
    inputsChanged = true;
    mediaOptions.remove('region');
    mediaOptions.remove('editMode');
    mediaOptions.remove('fromOriginal');
    error = notice = '';
    update();
  }

  static const videoTypes = ['mp4', 'mov', 'm4v', 'webm', 'mkv'];
  static const photoTypes = ['jpg', 'jpeg', 'png', 'webp'];
  bool _photo(String path) =>
      photoTypes.contains(path.split('.').last.toLowerCase());
  bool get photoMode =>
      mediaMode && selectedFiles.length == 1 && _photo(selectedFiles.single);
  bool get hasPreviousPhoto =>
      photoMode &&
      pendingFiles.isEmpty &&
      (run?['deliverables'] as List? ?? []).any(
        (f) => f['name'] == '创意主图.png' && f['imported'] != true,
      );
  String get mediaEditMode {
    final selected = mediaOptions['editMode'];
    if (mediaMode && (selected == 'studio' || selectedFiles.length > 1))
      return 'studio';
    if (selected == 'free' ||
        selected == 'product' ||
        (photoMode && selected == 'region')) {
      return selected;
    }
    return 'auto';
  }

  bool _video(String path) =>
      videoTypes.contains(path.split('.').last.toLowerCase());
  static const defaultMedia = {
    'cover': true,
    'poster': true,
    'clip': true,
    'seconds': 15,
  };
  Json mediaOptions = Json.from(defaultMedia);
  List<Json> posterModels = [];
  List<Json> studioModels = [];
  bool get studioMode =>
      !textImageMode && !cloudMediaMode && mediaEditMode == 'studio';
  Json? get textImageModel {
    final id = mediaOptions['posterModel'] ?? 'auto';
    return id == 'auto'
        ? posterModels.firstOrNull
        : posterModels.where((m) => m['id'] == id).firstOrNull;
  }

  bool get hasVideo => selectedFiles.any(_video);
  Json? get imagePlanner => [config, ...connections]
      .where(
        (p) =>
            localProfile(p) &&
            p['localModelId'] == null &&
            connectionExecutionLocation(p) == 'edge' &&
            p['protocol'] == 'chat' &&
            p['model'].toString().toLowerCase().contains('qwen4'),
      )
      .firstOrNull;
  String? get studioModel =>
      studioModels.any((m) => m['id'] == mediaOptions['studioModel'])
      ? mediaOptions['studioModel']
      : studioModels.firstOrNull?['id'];

  Json? get mediaModel {
    final candidates = [config, ...connections].where(
      (p) =>
          localProfile(p) &&
          p['localModelId'] == null &&
          p['protocol'] == 'chat' &&
          connectionExecutionLocation(p) == 'edge' &&
          p['supportsVision'] != false &&
          (p['model'] ?? '').toString().isNotEmpty,
    );
    return candidates
            .where((p) => p['model'].toString().toLowerCase().contains('qwen4'))
            .firstOrNull ??
        candidates.where((p) => p['supportsVision'] == true).firstOrNull;
  }

  void _startMedia(String question) {
    final textImage = textImageMode;
    final optimize = textImage && mediaOptions['optimizePrompt'] != false;
    final planner = optimize ? imagePlanner ?? mediaModel : mediaModel;
    final image = photoMode && !studioMode;
    final native = textImage || image;
    final modelName = textImage ? (textImageModel?['name']) : 'FLUX.2 Klein 4B';
    final profile = native
        ? {
            'name': modelName,
            'model': modelName,
            'protocol': 'native',
            'inferenceMode': 'local',
          }
        : mediaModel;
    final compare = mediaOptions['compare'] == true;
    if (textImage && modelName == null) {
      error = posterModels.isEmpty ? '未检测到本机生图模型，请安装后重启应用' : '所选生图模型不可用，请重新选择';
    } else if (studioMode &&
        (selectedFiles.isEmpty ||
            selectedFiles.length > 6 ||
            selectedFiles.where(_video).length > 1)) {
      error = '商业精修可选择 1–6 份素材，最多一个视频';
    } else if (studioMode && studioModel == null) {
      error = '未检测到精修模型，请安装 FLUX.2 Klein 或 Mage-Flow Edit Turbo 后重启应用';
    } else if (!native &&
        !studioMode &&
        (selectedFiles.length != 1 || !_video(selectedFiles.single))) {
      error = '请先添加一张图片或一个视频';
    } else if (mediaEditMode == 'region' && mediaOptions['region'] == null) {
      error = '请先框选需要修改的区域';
    } else if (image && question.trim().length > 1000) {
      error = '请将图片修改要求控制在 1000 字以内';
    } else if (profile == null) {
      error = '请在模型服务中配置支持图片的本机 Qwen4 连接（127.0.0.1 或 localhost）';
    } else {
      busy = true;
      error = notice = '';
      send({
        'type': 'run',
        'mode': native ? 'local' : 'rwkv',
        'persona': persona,
        'media': textImage
            ? {
                'kind': 'text',
                if (compare && optimize) 'compare': true,
                'optimizePrompt': optimize,
                'posterModel': mediaOptions['posterModel'] ?? 'auto',
                'posterDetail': mediaOptions['posterDetail'] == true,
                'aspectRatio': mediaOptions['aspectRatio'] ?? '3:4',
              }
            : image
            ? {
                'kind': 'image',
                if (compare) 'compare': true,
                'editMode': mediaEditMode,
                if (mediaEditMode == 'region') 'region': mediaOptions['region'],
                'posterDetail': mediaOptions['posterDetail'] == true,
                'fromOriginal': mediaOptions['fromOriginal'] == true,
              }
            : studioMode
            ? {
                'editMode': 'studio',
                if (compare) 'compare': true,
                'studioModel': studioModel,
                'posterDetail': mediaOptions['posterDetail'] == true,
                'clip': hasVideo && mediaOptions['clip'] == true,
                if (hasVideo && mediaOptions['subtitles'] == false)
                  'subtitles': false,
                'seconds': mediaOptions['seconds'] ?? 15,
              }
            : {...mediaOptions, 'editMode': mediaEditMode},
        if (pendingFiles.isNotEmpty && revision == null) 'newMediaInput': true,
        'question': question.trim(),
        'privateData': true,
        'responseLanguage': responseLanguage == 'auto'
            ? uiLanguage
            : responseLanguage,
        'sourceMode': textImage ? 'text' : 'files',
        'selectedFiles': List.of(selectedFiles),
        'workspace': '',
        if (runId.isNotEmpty) 'parentRunId': runId,
        if (revision != null) 'revision': revision,
        if (exhibition) 'exhibition': true,
        'reuseInputs': false,
        'config': profile,
        'price': referencePrice,
        'routing': {
          'mode': 'edge',
          'deviceOnly': true,
          'edge': planner ?? profile,
        },
      });
      if (error.isEmpty) {
        mediaOptions.remove('fromOriginal');
        mediaOptions.remove('region');
        inputsChanged = false;
        pendingFiles = [];
      }
    }
    update();
  }

  Json mcpProfiles = {};
  String toolFolder = '', toolUrl = '', toolToken = '';
  bool useFolder = false, useMcp = false, useStatistics = false;
  static const statisticsId = 'buddy:statistics';
  bool get statisticsInstalled => mcpProfiles[statisticsId] == statisticsId;

  Future<void> savePlugins(Json next) async {
    final before = mcpProfiles;
    mcpProfiles = Json.from(next);
    await savePreferences();
    if (_preferencesError.isNotEmpty) {
      mcpProfiles = before;
      throw StateError(_preferencesError);
    }
    if (!statisticsInstalled) useStatistics = false;
    if (!next.containsValue(toolUrl)) {
      useMcp = false;
      toolToken = '';
      toolUrl = '';
    }
    update();
  }

  Json? pendingApproval;

  List<Json> get availableExperts => [
    ...expertLibrary,
    for (final template in installedTemplates) ..._maps(template['members']),
  ];

  Future<void> installTemplate(Json item) async {
    final template = parseAgentTemplate(item);
    if (installedTemplates.any((t) => t['id'] == template['id'])) {
      throw StateError('该标识已安装，请先移除旧版或更换模板标识');
    }
    installedTemplates = [...installedTemplates, template];
    update();
    await savePreferences();
    if (_preferencesError.isNotEmpty) {
      installedTemplates.remove(template);
      update();
      throw StateError(_preferencesError);
    }
  }

  void useTemplate(Json item) {
    if (busy) return;
    final template = parseAgentTemplate(item);
    newTask();
    if (template['mode'] == 'single') {
      persona = _maps(template['members']).single;
    } else {
      groupChat = true;
      team = templateTeam(template);
    }
    update();
  }

  Future<void> removeTemplate(String id) async {
    final original = installedTemplates;
    installedTemplates = original.where((item) => item['id'] != id).toList();
    update();
    await savePreferences();
    if (_preferencesError.isNotEmpty) {
      installedTemplates = original;
      update();
      throw StateError(_preferencesError);
    }
  }

  Future<Json> checkTools(Json options) async {
    if (inferenceRoute == 'edge' && options['url'] != null)
      throw StateError('仅本地模式禁止外部 MCP 请求');
    if (!connected || busy) throw StateError('请先连接服务并等待任务结束');
    final id = 'tools-${DateTime.now().microsecondsSinceEpoch}';
    final pending = Completer<Json>();
    _requests[id] = pending;
    send({'type': 'tools.test', 'requestId': id, 'options': options});
    try {
      return await pending.future.timeout(const Duration(seconds: 30));
    } finally {
      _requests.remove(id);
    }
  }

  void decideTool(Json request, bool approved) {
    if (pendingApproval != request || request['runId'] != runId) return;
    pendingApproval = null;
    send({
      'type': 'tool.decision',
      'runId': runId,
      'requestId': request['requestId'],
      'approved': approved,
    });
    update();
  }

  Json team = creativeTeam;

  void configureTeam(bool enabled, Json value) {
    if (busy) return;
    concierge = 'off';
    persona = null;
    groupChat = enabled;
    team = value;
    final saved = {for (final member in expertLibrary) member['id']: member};
    for (final member in _maps(value['members'])) {
      saved[member['id']] = member;
    }
    expertLibrary = saved.values.toList();
    update();
    unawaited(savePreferences());
  }

  String error = '';
  String notice = '';
  String workspace = '';
  String sampleWorkspace = '';
  String sourceMode = 'directory';
  List<String> selectedFiles = [];
  // Pending chips are separate from the files retained for follow-up context.
  List<String> pendingFiles = [];
  String dataRoot = '';
  String mode = 'local';
  Json? run;
  List<Json> history = [];
  List<Json> otherVersions = [];
  String latestId = '';
  List<Json> events = [];
  List<Json> traces = [];
  List<Json> turns = [];
  Json config = {
    'baseUrl': '',
    'model': '',
    'protocol': 'chat',
    'concurrency': 2,
  };
  List<Json> localModels = [];
  Json localModelState = {'status': 'idle', 'message': '尚未加载模型'};
  bool localRuntimeAvailable = false;
  bool localModelOperation = false;
  String htmlPreview = '';
  bool htmlPreviewVerified = false;
  final Map<int, Json> htmlPagePreviews = {};
  Json? _webPreview;
  int _webPreviewRevision = 0;

  Json? get webPreview {
    final selected = _webPreview;
    if (selected == null ||
        selected['followLive'] != true ||
        selected['runId'] != runId) {
      return selected;
    }
    final index = selected['pageIndex'] as int;
    final generation = run?['htmlGeneration'] as Map? ?? {};
    final pages = _maps(generation['pages']);
    final page =
        pages.where((p) => p['pageIndex'] == index).firstOrNull ?? generation;
    final live = htmlPagePreviews[index];
    final sameAttempt = selected['startedAt'] == generation['startedAt'];
    return {
      ...selected,
      'html':
          live?['html'] ??
          (index == 0 && htmlPreview.isNotEmpty
              ? htmlPreview
              : sameAttempt
              ? selected['html']
              : ''),
      'verified':
          live?['verified'] ??
          (index == 0 && htmlPreview.isNotEmpty
              ? htmlPreviewVerified
              : selected['verified']),
      'status': page['status'] ?? selected['status'],
      'contentMode': page['contentMode'] ?? selected['contentMode'],
      'documentComplete':
          page['documentComplete'] == true ||
          sameAttempt && selected['documentComplete'] == true,
    };
  }

  List<Json> get webPreviewPages {
    final selected = _webPreview;
    if (selected == null) return [];
    final state = runId == selected['runId']
        ? run
        : turns.where((t) => t['id'] == selected['runId']).firstOrNull;
    final files = _maps(
      state?['deliverables'],
    ).where((f) => f['format'] == 'html').toList();
    final stage = state?['htmlGeneration'] as Map? ?? {};
    final pages = _maps(stage['pages']);
    if (pages.isNotEmpty) {
      return [
        for (final page in pages)
          {
            ...page,
            'name': '网页 ${(page['pageIndex'] as num? ?? 0) + 1}',
            'fileId': files
                .where((f) => f['id'] == page['fileId'])
                .firstOrNull?['id'],
            'canOpen':
                selected['runId'] == runId ||
                files.any((f) => f['id'] == page['fileId']),
          },
      ];
    }
    return [
      for (var i = 0; i < files.length; i++)
        {'pageIndex': i, 'fileId': files[i]['id'], 'name': files[i]['name']},
    ];
  }

  void closeWebPreview() {
    _webPreviewRevision++;
    _webPreview = null;
    update();
  }

  void openHtmlPreview(
    String id,
    int pageIndex, {
    String html = '',
    bool verified = false,
    String status = 'running',
    String contentMode = 'free-html',
    bool documentComplete = false,
  }) {
    _webPreviewRevision++;
    _webPreview = {
      'runId': id,
      'pageIndex': pageIndex,
      'name': '网页 ${pageIndex + 1}',
      'html': html,
      'verified': verified,
      'status': status,
      'contentMode': contentMode,
      'followLive': id == runId,
      'loading': false,
      'documentComplete': documentComplete,
      'startedAt': id == runId ? run?['htmlGeneration']?['startedAt'] : null,
    };
    update();
  }

  void requestHtmlPreview() =>
      send({'type': 'html.preview.read', 'runId': runId});

  String get report => run?['report'] as String? ?? '';
  String get answer => run?['answer'] as String? ?? '';
  bool get usesLocalModel =>
      mode == 'rwkv' && taskConfig['inferenceMode'] == 'local';
  String get connectionLabel => mode == 'local'
      ? '本地演示'
      : '${inferenceRouteLabel(inferenceRoute)} · ${taskConfig['name'] as String? ?? '模型服务'}';
  String get reportPath => run?['reportPath'] as String? ?? '';
  String get runId => run?['id'] as String? ?? '';
  Json? get ocrProgress => run?['ocrProgress'] is Map
      ? Map<String, dynamic>.from(run!['ocrProgress'] as Map)
      : null;
  bool get recognizingImages =>
      run?['status'] == 'running' &&
      (ocrProgress?['total'] as num? ?? 0) > 0 &&
      ocrProgress?['phase'] != 'completed';

  Json? get generationSpeed {
    final models = traces.where((trace) => trace['kind'] == 'model').toList();
    if (models.isEmpty) return null;
    if (run?['team'] is Map) {
      final active = models
          .where((trace) => trace['status'] == 'running')
          .toList();
      final counted = models.where((trace) => trace['generation'] is Map);
      final generating = active.where((trace) => trace['generation'] is Map);
      final rates = generating
          .map((trace) => trace['generation']['tokensPerSecond'])
          .whereType<num>();
      return {
        'completionTokens': counted.fold<num>(
          0,
          (sum, trace) =>
              sum + (trace['generation']['completionTokens'] as num? ?? 0),
        ),
        'tokensPerSecond': rates.isEmpty
            ? null
            : rates.fold<num>(0, (sum, rate) => sum + rate),
        'source':
            counted.any((trace) => trace['generation']['source'] == 'estimated')
            ? 'estimated'
            : 'usage',
        'speedEstimated': generating.any(
          (trace) => trace['generation']['source'] == 'estimated',
        ),
        'activeRequests': active.length,
        'queuedRequests': active
            .where((trace) => trace['phase'] == 'queued')
            .length,
      };
    }
    final generation = models.last['generation'];
    return generation is Map ? Map<String, dynamic>.from(generation) : null;
  }

  void update() {
    if (_disposed) return;
    final key = jsonEncode([
      connected,
      mode,
      inferenceRoute,
      _modelKey(taskConfig),
    ]);
    if (_monitoredModel != key) {
      _monitoredModel = key;
      _modelRevision++;
      modelApiState = 'unknown';
      modelApiDetail = '';
      lastModelSuccess = null;
      if (connected && _process != null && !busy)
        scheduleMicrotask(refreshModelConnection);
    }
    notifyListeners();
  }

  Future<String> _findService() async {
    final overridden =
        serviceEnvironment?['RWKVBUDDY_SERVICE_DIR'] ??
        Platform.environment['RWKVBUDDY_SERVICE_DIR'];
    final exe = File(Platform.resolvedExecutable).parent.path;
    final project = Directory.current.path;
    final projectService = '$project${Platform.pathSeparator}agent-service';
    final useProjectService =
        kDebugMode &&
        await File('$project${Platform.pathSeparator}pubspec.yaml').exists() &&
        await File(
          '$project${Platform.pathSeparator}lib${Platform.pathSeparator}agent_controller.dart',
        ).exists();
    for (final path in [
      ?overridden,
      if (useProjectService) projectService,
      '$exe${Platform.pathSeparator}agent-service',
      if (Platform.isMacOS) '$exe/../Resources/agent-service',
      projectService,
    ]) {
      if (await File('$path${Platform.pathSeparator}service.mjs').exists()) {
        return path;
      }
    }
    throw const FileSystemException('找不到本地执行服务，请从项目目录运行，或使用完整发布目录');
  }

  Future<void> connect() async {
    if (_connecting || connected || _disposed) return;
    _connecting = true;
    historyLoading = true;
    final historyVersion = ++_historyVersion;
    error = '';
    update();
    try {
      final root = await _findService();
      unawaited(_preloadHistory(root, historyVersion));
      final bundled =
          '$root${Platform.pathSeparator}runtime${Platform.pathSeparator}${Platform.isWindows ? 'node.exe' : 'node'}';
      final node = await File(bundled).exists() ? bundled : 'node';
      final process = await Process.start(
        node,
        ['$root${Platform.pathSeparator}service.mjs'],
        workingDirectory: root,
        environment: serviceEnvironment,
      );
      if (_disposed) {
        process.kill();
        return;
      }
      _process = process;
      process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            (line) {
              try {
                _event(Map<String, dynamic>.from(jsonDecode(line) as Map));
              } catch (_) {
                error = '本地服务返回了无法识别的数据';
                update();
              }
            },
            onError: (_) {
              error = '本地服务连接中断';
              update();
            },
          );
      process.stderr.transform(utf8.decoder).listen((_) {});
      unawaited(
        process.exitCode.then((code) {
          if (_disposed || _process != process) return;
          connected = false;
          _modelPoll?.cancel();
          historyLoading = false;
          busy = false;
          pendingApproval = null;
          _process = null;
          error = '本地执行服务已退出（$code），可点击重新连接。';
          if (exhibition) {
            exhibition = false;
            _restoreExhibition?.call();
            _restoreExhibition = null;
            history = [];
            newTask();
            error = '演示服务已退出，请重新连接。';
          }
          localModelState = {'status': 'idle', 'message': '本地执行服务已退出'};
          for (final request in _requests.values) {
            if (!request.isCompleted) {
              request.complete({'ok': false, 'summary': error});
            }
          }
          _requests.clear();
          update();
        }),
      );
    } catch (exception) {
      error = '无法启动本地服务：$exception';
      historyLoading = false;
    } finally {
      _connecting = false;
      update();
    }
  }

  Future<void> _preloadHistory(String serviceRoot, int version) async {
    try {
      final env = {...Platform.environment, ...?serviceEnvironment};
      final home = env[Platform.isWindows ? 'USERPROFILE' : 'HOME'] ?? '';
      String directory;
      if (dataRoot.isNotEmpty) {
        directory = dataRoot;
      } else if ((env['RWKVBUDDY_DATA_DIR'] ?? '').isNotEmpty) {
        final override = env['RWKVBUDDY_DATA_DIR']!;
        directory = File(override).isAbsolute
            ? override
            : '$serviceRoot/$override';
      } else if (Platform.isMacOS &&
          await Directory('$home/.local/share/RWKVBuddy/runs').exists()) {
        directory = '$home/.local/share/RWKVBuddy/runs';
      } else {
        final parent =
            env['APPDATA'] ??
            (Platform.isMacOS
                ? '$home/Library/Application Support'
                : '$home/.local/share');
        directory = '$parent/RWKVBuddy/runs';
      }
      final file = File('$directory/history-index.json');
      if (!await file.exists() || await file.length() > 4 * 1024 * 1024) return;
      final cache = jsonDecode(await file.readAsString());
      if (cache is! Map || cache['version'] != 1 || cache['runs'] is! List) {
        return;
      }
      final rows = _maps(cache['runs'])
          .where(
            (row) =>
                row['id'] is String &&
                RegExp(r'^[a-f0-9-]{36}$').hasMatch(row['id'] as String) &&
                row['question'] is String &&
                row['createdAt'] is String &&
                row['status'] is String,
          )
          .take(60)
          .toList();
      // A service reply or a deletion may already have supplied fresher data.
      if (_disposed || version != _historyVersion) return;
      history = rows;
      update();
    } catch (_) {
      // Cache failures never block the authoritative service history.
    }
  }

  void _event(Json event) {
    final payload = Map<String, dynamic>.from(event['payload'] as Map? ?? {});
    switch (event['type']) {
      case 'exhibition.result':
        _requests.remove(payload['requestId'])?.complete(payload);
        return;
      case 'attachment.result':
        final path = inspections.keys
            .where((k) => inspections[k]['requestId'] == payload['requestId'])
            .firstOrNull;
        if (path != null)
          inspections[path] = {
            ...payload,
            'state': payload['error'] != null
                ? '失败'
                : payload['image'] == true
                ? '待 OCR'
                : '已就绪',
          };
      case 'artifact.result':
      case 'tools.result':
        _requests.remove(payload['requestId'])?.complete(payload);
      case 'tool.confirm':
        if (busy && event['runId'] == runId) {
          pendingApproval = {...payload, 'runId': runId};
          update();
        }
        return;
      case 'tool.confirmed':
        if (pendingApproval?['requestId'] == payload['requestId']) {
          pendingApproval = null;
          update();
        }
        return;
      case 'backend.state':
        final wasReady = backendState['status'] == 'ready';
        backendState = payload;
        if (usesManagedBackend &&
            payload['status'] == 'ready' &&
            payload['profile'] is Map) {
          final profile = Map<String, dynamic>.from(payload['profile'] as Map);
          if (!wasReady ||
              config['baseUrl'] != profile['baseUrl'] ||
              config['model'] != profile['model']) {
            config = {...profile};
            final index = connections.indexWhere(
              (item) => item['id'] == profile['id'],
            );
            if (index >= 0) connections[index] = profile;
            unawaited(savePreferences());
          }
        }
      case 'backend.result':
        _requests.remove(payload['requestId'])?.complete(payload);
      case 'worker.result':
        _requests.remove(payload['requestId'])?.complete(payload);
      case 'local.models':
        _localModels(payload);
      case 'local.result':
        _requests.remove(payload['requestId'])?.complete(payload);
      case 'connection.result':
        final id = payload['requestId'] as String?;
        _requests.remove(id)?.complete(payload);
      case 'html.document.result':
        _requests.remove(payload['requestId'])?.complete(payload);
      case 'service.ready':
        posterModels = _maps(payload['posterModels']);
        studioModels = _maps(payload['studioModels']);
        _historyVersion++;
        backendState = Map<String, dynamic>.from(
          payload['backend'] as Map? ?? {},
        );
        if (payload['localModels'] is Map) {
          _localModels(
            Map<String, dynamic>.from(payload['localModels'] as Map),
          );
        }
        sampleWorkspace = payload['sampleWorkspace'] as String;
        dataRoot = payload['dataRoot'] as String;
        config['baseUrl'] = payload['baseUrl'];
        config['model'] = payload['model'];
        history = _maps(payload['runs']);
        unawaited(
          _loadPreferences().then((_) async {
            if (payload['defaultConnection'] is Map) {
              await installDefaultConnection(
                Map<String, dynamic>.from(payload['defaultConnection'] as Map),
              );
            }
            var cloudImported = false;
            try {
              await installCloudConnection(
                payload['cloudBootstrap'] is Map
                    ? Map<String, dynamic>.from(
                        payload['cloudBootstrap'] as Map,
                      )
                    : null,
              );
              cloudImported = true;
            } catch (_) {
              notice = '云端连接未能保存，请在端云路由设置中检查系统凭据库与连接配置';
            }
            connected = true;
            for (final path in pendingFiles) {
              if (!_readyToSend(path)) inspectFile(path);
            }
            if (payload['cloudBootstrap'] is Map && cloudImported) {
              send({'type': 'cloud.bootstrap.complete'});
            }
            historyLoading = false;
            if (autoLoadLocal &&
                usesLocalModel &&
                taskConfig['localModelId'] is String &&
                localModels.any((m) => m['id'] == taskConfig['localModelId']) &&
                localModelState['status'] != 'ready') {
              unawaited(
                loadLocalModel(taskConfig['localModelId'] as String).catchError(
                  (Object e) {
                    notice = '本地模型自动加载失败：$e';
                    update();
                  },
                ),
              );
            }
            if (usesManagedBackend &&
                (backendState['config'] as Map?)?['autoStart'] == true) {
              unawaited(
                backendCommand('backend.start').catchError((Object error) {
                  notice = '本机推理自动启动失败：$error';
                  update();
                }),
              );
            }
            _modelPoll?.cancel();
            _modelPoll = Timer.periodic(const Duration(seconds: 15), (_) {
              if (!busy) unawaited(refreshModelConnection());
            });
            update();
          }),
        );
      case 'history':
        _historyVersion++;
        history = _maps(payload['runs']);
        if (!busy && run != null) {
          final current = run?['conversationId'] ?? runId;
          final head = history
              .where((h) => (h['conversationId'] ?? h['id']) == current)
              .firstOrNull;
          if (head != null) latestId = head['id'];
        }
      case 'run.deleted':
        _historyVersion++;
        final deletedId = payload['runId'] as String;
        history.removeWhere((item) => item['id'] == deletedId);
        if (runId == deletedId ||
            (payload['conversationId'] != null &&
                (run?['conversationId'] ?? runId) ==
                    payload['conversationId'])) {
          newTask();
        } else {
          turns.removeWhere((item) => item['id'] == deletedId);
        }
      case 'run.started':
        // Commit the transition only after the service accepts the follow-up.
        // A rejected command must leave its parent available for the next try.
        if (run != null && payload['run']?['parentRunId'] == runId) {
          turns.add({
            ...run!,
            'traces': List<Json>.from(traces),
            'events': List<Json>.from(events),
          });
        }
        if (_webPreview?['followLive'] == true) {
          _webPreviewRevision++;
          _webPreview = null;
        }
        htmlPagePreviews.clear();
        htmlPreview = '';
        htmlPreviewVerified = false;
        run = Map<String, dynamic>.from(payload['run'] as Map);
        events = [];
        traces = [];
        latestId = runId;
        final group = run!['conversationId'] ?? runId;
        bool same(Json h) => (h['conversationId'] ?? h['id']) == group;
        final prior = history.where(same).firstOrNull;
        history = [
          {
            'id': runId,
            'conversationId': group,
            'pinned': prior?['pinned'] == true,
            'turnCount': (prior?['turnCount'] ?? 0) + 1,
            'question': prior?['question'] ?? run!['question'],
            'createdAt': run!['createdAt'],
            'status': 'running',
            'teamName': run?['team']?['name'] ?? '',
          },
          ...history.where((h) => !same(h)),
        ];
        busy = true;
        error = '';
      case 'run.loaded':
        projectRoot = payload['run']?['projectInfo']?['root'] ?? '';
        _webPreviewRevision++;
        _webPreview = null;
        htmlPagePreviews.clear();
        htmlPreview = '';
        htmlPreviewVerified = false;
        final loaded = Map<String, dynamic>.from(payload['run'] as Map);
        run = loaded;
        latestId = payload['latestId'] ?? runId;
        otherVersions = _maps(payload['branches']);
        persona = loaded['persona'] as Json?;
        mediaOptions = Json.from(loaded['media'] ?? defaultMedia)
          ..remove('fromOriginal')
          ..remove('region');
        privateData = loaded['privateData'] == true;
        concierge = 'off';
        useStatistics = useFolder = useMcp = false;
        groupChat = loaded['team'] is Map;
        if (groupChat) team = Map<String, dynamic>.from(loaded['team'] as Map);
        events = _maps(loaded['events']);
        traces = _maps(loaded['traces']);
        turns = _maps(payload['turns']);
        inputsChanged = false;
        workspace = loaded['workspace'] as String;
        sourceMode = loaded['sourceMode'] as String? ?? 'directory';
        selectedFiles = List<String>.from(
          loaded['selectedFiles'] as List? ?? [],
        );
        pendingFiles = [];
        error = loaded['error'] as String? ?? '';
        if (loaded['htmlGeneration']?['fileId'] != null) requestHtmlPreview();
      case 'trace.started':
      case 'trace.finished':
        final trace = Map<String, dynamic>.from(payload['trace'] as Map);
        if (event['type'] == 'trace.finished' &&
            event['runId'] == runId &&
            trace['kind'] == 'model' &&
            (trace['location'] == null ||
                trace['location'] ==
                    (inferenceRoute == 'cloud' ? 'cloud' : 'edge')) &&
            (trace['name'] == null || trace['name'] == taskConfig['model']) &&
            mode == 'rwkv') {
          if (trace['status'] == 'completed') {
            _setModelSuccess();
          } else if (RegExp(
            r'连接失败|连接中断|断开连接|网络|HTTP (?:401|403|404|5\d\d)|未加载|尚未加载',
          ).hasMatch(trace['error'] as String? ?? '')) {
            _setModelFailure(trace['error'] as String);
          }
        }
        final index = traces.indexWhere((item) => item['id'] == trace['id']);
        if (index < 0) {
          traces.add(trace);
        } else {
          traces[index] = trace;
        }
      case 'trace.delta':
        final index = traces.indexWhere((item) => item['id'] == payload['id']);
        if (index >= 0) traces[index].addAll(payload);
      case 'worker.recovering':
        notice = payload['message'] as String? ?? '正在恢复 RWKV 子任务';
      case 'team.updated':
        run?['team'] = payload['team'];
        run?['template'] = payload['template'];
      case 'team.assigned':
        run?['tasks'] = {
          for (final task in _maps(payload['tasks'])) task['roleId']: task,
        };
        run?['assignmentSummary'] = payload['summary'];
      case 'message.updated':
        final message = Map<String, dynamic>.from(payload['message'] as Map);
        final messages = _maps(run?['messages']);
        final index = messages.indexWhere(
          (item) => item['id'] == message['id'],
        );
        if (index < 0) {
          messages.add(message);
        } else {
          messages[index] = message;
        }
        run?['messages'] = messages;
      case 'plan.created':
        run?['template'] = payload['template'];
      case 'input.ocr_progress':
      case 'input.ocr_delta':
        run?['ocrProgress'] = Map<String, dynamic>.from(payload);
      case 'input.batch_progress':
        run?['batchProgress'] = Map<String, dynamic>.from(payload);
      case 'input.completed':
        run?['attachments'] = payload['attachments'];
      case 'input.coverage':
        run?['coverage'] = payload['coverage'];
      case 'input.resolved':
        workspace = payload['workspace'] as String;
        sourceMode = 'directory';
        selectedFiles = [];
        pendingFiles = [];
        run?.addAll(payload);
      case 'html.preview':
        if (event['runId'] != runId) break;
        final pageIndex = (payload['pageIndex'] as num?)?.toInt() ?? 0;
        htmlPagePreviews[pageIndex] = Map<String, dynamic>.from(payload);
        if (pageIndex != 0) break;
        htmlPreview = payload['html'] as String? ?? '';
        htmlPreviewVerified = payload['verified'] == true;
      case 'html.updated':
        if (payload['status'] == 'running' &&
            (payload['characters'] as num? ?? 0) == 0 &&
            (run?['htmlGeneration']?['startedAt'] != payload['startedAt'] ||
                run?['htmlGeneration']?['status'] != 'running')) {
          htmlPagePreviews.clear();
          htmlPreview = '';
          htmlPreviewVerified = false;
        }
        run?['htmlGeneration'] = Map<String, dynamic>.from(payload);
      case 'analysis.completed':
        run?['answer'] = payload['answer'];
        run?['report'] = payload['report'];
        run?['reportPath'] = payload['reportPath'];
      case 'routing.offline':
        if (event['runId'] == runId) {
          takingOver = true;
          networkChange('offline');
        }
      case 'routing.decided':
        if (payload['strategy'] == 'edge-only' &&
            payload['reason'].toString().contains('敏感')) {
          privateData = true;
          run?['privateData'] = true;
        }
        final routing = Map<String, dynamic>.from(
          run?['routing'] as Map? ?? {},
        );
        routing['mode'] = payload['mode'] ?? routing['mode'];
        routing['decisions'] = [..._maps(routing['decisions']), payload]
            .skip((_maps(routing['decisions']).length - 99).clamp(0, 100000))
            .toList();
        run?['routing'] = routing;
      case 'files.created':
        run?['deliverables'] = payload['files'];
      case 'run.error':
        error = payload['message'] as String;
      case 'run.finished':
        pendingApproval = null;
        run?.addAll(payload);
        if (payload['workspace'] is String) {
          workspace = payload['workspace'] as String;
          sourceMode = payload['sourceMode'] as String? ?? sourceMode;
        }
        busy = false;
        error = payload['error'] as String? ?? '';
        if (takingOver) {
          final interruptedId = runId;
          if (run?['status'] == 'pending' &&
              run?['clarification'] == null &&
              run?['routing']?['mode'] != 'edge') {
            if (useFolder || run?['usedExternalTools'] == true) {
              notice = '已保留工具结果，请确认后继续，避免重复写入';
            } else if (localProfile(config) && mode == 'rwkv') {
              scheduleMicrotask(() {
                if (!_disposed &&
                    takingOver &&
                    runId == interruptedId &&
                    !busy &&
                    inferenceRoute == 'edge')
                  replay(run!);
                takingOver = false;
              });
              break;
            } else {
              notice = '本机模型未就绪，任务待处理';
            }
          }
          takingOver = false;
        }
      case 'report.exported':
        notice = '报告已保存到 ${payload['path']}';
      case 'file.exported':
        notice = '成果文件已保存到 ${payload['path']}';
      case 'trace.exported':
        notice = '执行轨迹已保存到 ${payload['path']}';
      case 'service.error':
        error = payload['message'] as String;
        if (mode == 'rwkv' &&
            RegExp(
              r'模型.*(?:连接失败|未加载|不可用)|HTTP (?:401|403|404|5\d\d)',
            ).hasMatch(error))
          _setModelFailure(error);
        if (run == null || run!['status'] != 'running') busy = false;
    }
    if (event['runId'] == runId &&
        event['type'] != 'run.started' &&
        event['type'] != 'html.preview' &&
        event['type'] != 'trace.delta' &&
        event['type'] != 'input.ocr_delta') {
      events.add(event);
      if (events.length > 1200) events.removeAt(0);
    }
    update();
  }

  static List<Json> _maps(dynamic value) => (value as List? ?? [])
      .map((v) => Map<String, dynamic>.from(v as Map))
      .toList();
  void send(Json command) {
    if (!connected || _process == null) {
      error = '本地服务尚未连接';
      busy = false;
      update();
      return;
    }
    _process!.stdin.writeln(jsonEncode(command));
  }

  void start(String question) => startManaged(question, null);
  void startManaged(
    String question,
    Json? managedTeam, {
    bool confirmImageUpload = false,
    bool chatOnly = false,
  }) {
    if (busy || switchingExhibition || question.trim().isEmpty) return;
    final members =
        (managedTeam ?? (groupChat ? team : null))?['members'] as List? ?? [];
    final localRole =
        members.any((m) => m['route'] == 'edge') ||
        (managedTeam == null && !groupChat && persona?['route'] == 'edge');
    final financial = hasFinancialInput([
      question,
      workspace,
      ...selectedFiles,
      projectRoot,
      if (useFolder) toolFolder,
      if (managedTeam != null || groupChat)
        jsonEncode(managedTeam ?? team)
      else if (persona != null)
        jsonEncode(persona),
    ]);
    final locked =
        financial ||
        protectedReason.isNotEmpty ||
        privateData ||
        run?['privateData'] == true ||
        localRole;
    final forceDevice = locked && (financial || inferenceRoute != 'edge');
    if ((inferenceRoute == 'edge' || locked) && useMcp) {
      error = '仅本地模式禁止外部插件';
      update();
      return;
    }
    if (_process != null && pendingFiles.any((p) => !_readyToSend(p))) {
      error = '请等待解析完成，失败项可重试或移除';
      update();
      return;
    }
    if (!chatOnly && managedTeam == null && wantsCloudImage(question)) {
      if (locked) {
        error = '财务、敏感资料或未授权项目不能用于云端生图，请使用本机生图';
        update();
        return;
      }
      _startCloudImage(question, confirmImageUpload);
      return;
    }
    if (mediaMode) {
      _startMedia(question);
      return;
    }
    if (inferenceRoute == 'cloud' && !forceDevice && imageOnly) {
      error = '当前仅配置了云端生图模型。普通问答请另选云端对话模型，或切换到全端侧';
      update();
      return;
    }
    if (selectedFiles.any(_video)) {
      error = '请在新对话中使用自媒体创作助手处理视频';
      update();
      return;
    }
    // Apply the stricter policy before validating cloud credentials. Keep the
    // user's global selection unchanged for other conversations.
    final primary = forceDevice ? config : taskConfig;
    final render = forceDevice
        ? (workerConnection ??
              (config['protocol'] == 'chat' && config['localModelId'] == null
                  ? {...config, 'htmlTransport': 'openai-chat'}
                  : null))
        : htmlConnection;
    final routing = forceDevice
        ? <String, dynamic>{
            ...routingCommand,
            'mode': 'edge',
            'checkNetwork': false,
            'privateData': true,
            'lockReason': financial
                ? '财务资料敏感，仅限本机处理'
                : protectedReason.isNotEmpty
                ? protectedReason
                : localRole
                ? '仅本地角色及其依赖内容'
                : '敏感会话仅限本机处理',
            'edgeHtml': ?render,
          }
        : routingCommand;
    if (forceDevice) routing.remove('cloud');
    if ((persona != null || useFolder || useMcp || useStatistics) &&
        mode != 'rwkv') {
      error = '请先在模型服务中启用推理模型';
      update();
      return;
    }
    if (mode == 'rwkv' && financial && !localProfile(primary)) {
      error = '财务资料仅限本机处理，请选择本机模型或 127.0.0.1 服务';
      update();
      return;
    }
    if (mode == 'rwkv' &&
        !forceDevice &&
        !localChatWithCloudImages &&
        inferenceRoute != 'edge' &&
        (cloudConnection == null ||
            (cloudConnection!['apiKey'] as String? ?? '').isEmpty)) {
      error = '请先在“模型服务 → 云端 API”配置云端连接与 API Key';
      update();
      return;
    }
    if (mode == 'rwkv' &&
        (forceDevice || inferenceRoute != 'cloud') &&
        connectionExecutionLocation(config) != 'edge') {
      error = '全端侧或端云混合需要先选择本机或局域网的端侧主模型';
      update();
      return;
    }
    if (delegateToRwkv && (mode != 'rwkv' || render == null)) {
      error = '请先启用主模型，并在模型服务中配置 RWKV 网页生成连接';
      update();
      return;
    }
    if (primary['localModelId'] != null &&
        mode == 'rwkv' &&
        (localModelState['status'] != 'ready' ||
            localModelState['modelId'] != primary['localModelId'])) {
      error = '请在“模型服务 → 本地模型”中加载此模型后再使用';
      update();
      return;
    }
    if ((groupChat || managedTeam != null) && mode != 'rwkv') {
      error = '专家团群聊需要模型，请先在“模型服务”中启用本地 API 或本地模型';
      update();
      return;
    }
    if (sourceMode == 'files' && selectedFiles.isEmpty) {
      error = '请先添加文件或选择资料目录';
      update();
      return;
    }
    error = '';
    notice = '';
    busy = true;
    final parentRunId = runId;
    final reuse =
        parentRunId.isNotEmpty &&
        !inputsChanged &&
        run?['media']?['cloud'] != true;
    final actualSource = sourceMode == 'files'
        ? 'files'
        : workspace.isEmpty
        ? 'text'
        : 'directory';
    send({
      'type': 'run',
      if (exhibition) 'exhibition': true,
      if (locked) 'privateData': true,
      'responseLanguage': responseLanguage == 'auto'
          ? uiLanguage
          : responseLanguage,
      if (projectRoot.isNotEmpty)
        'project': {'root': projectRoot, ...projectSettings},
      if (retryRole != null) 'retryRole': retryRole,
      if (revision != null) 'revision': revision,
      if (takingOver) 'takeover': true,
      if (pageOnly) 'pageOnly': true,
      'price': referencePrice,
      'question': question.trim(),
      'workspace': workspace,
      'sourceMode': actualSource,
      if (parentRunId.isNotEmpty) 'parentRunId': parentRunId,
      'reuseInputs': reuse,
      'selectedFiles': List<String>.from(selectedFiles),
      'mode': mode,
      'outputMode': 'auto',
      if (managedTeam != null)
        'team': managedTeam
      else if (groupChat)
        'team': team,
      if (!groupChat && managedTeam == null && persona != null)
        'persona': persona,
      if (useFolder || useMcp || (useStatistics && statisticsInstalled))
        'extensions': {
          if (useStatistics && statisticsInstalled && !useMcp)
            'builtin': 'statistics',
          if (useFolder) 'folder': toolFolder,
          if (useMcp) 'url': toolUrl,
          if (useMcp && toolToken.isNotEmpty) 'token': toolToken,
        },
      'config': primary,
      if (mode == 'rwkv') 'routing': routing,
      if (delegateToRwkv) 'htmlConfig': render,
      if (delegateToRwkv) 'htmlPageCount': htmlPageCount,
      if (delegateToRwkv) 'htmlMaxCharacters': htmlMaxCharacters,
      if (delegateToRwkv) 'htmlBindData': htmlBindData,
    });
    if (error.isEmpty) {
      inputsChanged = false;
      pendingFiles = [];
    }
    update();
  }

  void retryHtml() {
    if (busy || htmlConnection == null || answer.isEmpty) return;
    if (run?['routing']?['price'] != null && delegateToRwkv) {
      pageOnly = true;
      replay(run!);
      pageOnly = false;
      return;
    }
    if (inferenceRoute == 'cloud' &&
        (privateData || run?['privateData'] == true)) {
      error = '敏感会话不能使用云端模型，请切换端侧';
      update();
      return;
    }
    busy = true;
    error = '';
    send({
      'type': 'html.retry',
      'price': referencePrice,
      'runId': runId,
      'htmlConfig': htmlConnection,
      'routing': routingCommand,
      'htmlPageCount': htmlPageCount,
      'htmlMaxCharacters': htmlMaxCharacters,
      'htmlBindData': htmlBindData,
      'config': taskConfig,
    });
    update();
  }

  Future<Json> artifact(Json options) async {
    if (_process == null || !connected) throw StateError('服务未就绪');
    final id = 'output-${DateTime.now().microsecondsSinceEpoch}';
    final pending = Completer<Json>();
    _requests[id] = pending;
    try {
      send({...options, 'type': 'artifact', 'requestId': id});
      final value = await pending.future.timeout(const Duration(seconds: 60));
      if (value['error'] != null) throw StateError(value['error']);
      return value;
    } finally {
      _requests.remove(id);
    }
  }

  Future<Json> readHtmlDocument(String id, String fileId) async {
    if (!connected || _process == null) {
      return {'ok': false, 'summary': '本地执行服务尚未连接，请连接后重试'};
    }
    final requestId = 'html-${DateTime.now().microsecondsSinceEpoch}';
    final pending = Completer<Json>();
    _requests[requestId] = pending;
    try {
      send({
        'type': 'html.document.read',
        'requestId': requestId,
        'runId': id,
        'fileId': fileId,
      });
      return await pending.future.timeout(const Duration(seconds: 15));
    } on TimeoutException {
      return {'ok': false, 'summary': '读取网页超时，请重试'};
    } catch (error) {
      return {'ok': false, 'summary': '读取网页失败：$error'};
    } finally {
      _requests.remove(requestId);
    }
  }

  Future<void> openHtml(String id, String fileId) async {
    final revision = ++_webPreviewRevision;
    _webPreview = {
      'runId': id,
      'fileId': fileId,
      'name': '网页预览',
      'loading': true,
    };
    update();
    final result = await readHtmlDocument(id, fileId);
    if (_disposed || revision != _webPreviewRevision) return;
    _webPreview = {
      ..._webPreview!,
      'loading': false,
      if (result['ok'] == true) ...{
        'html': result['html'],
        'file': result['file'],
        'name': result['file']?['name'] ?? '网页预览',
        'verified': true,
        'status': 'completed',
        'contentMode': result['contentMode'] ?? 'free-html',
      } else
        'error': result['summary'] ?? '读取网页失败，请重试',
    };
    update();
  }

  void cancel() {
    takingOver = false;
    send({
      'type': 'cancel',
      if (run?['status'] == 'running' ||
          run?['htmlGeneration']?['status'] == 'running')
        'runId': runId,
    });
  }

  void pinRun(String id, bool pinned) =>
      send({'type': 'run.pin', 'runId': id, 'pinned': pinned});
  void deleteRun(String id, {int? turnCount}) => send({
    'type': turnCount == null ? 'run.delete' : 'conversation.delete',
    'runId': id,
    if (turnCount != null) 'turnCount': turnCount,
  });
  void load(String id) {
    if (!busy) send({'type': 'load', 'runId': id});
  }

  void newTask() {
    if (busy) return;
    latestId = '';
    otherVersions = [];
    privateData = false;
    mediaOptions = Json.from(defaultMedia);
    inspections.clear();
    concierge = 'off';
    persona = null;
    useStatistics = useFolder = useMcp = false;
    _webPreviewRevision++;
    _webPreview = null;
    groupChat = false;
    run = null;
    events = [];
    traces = [];
    turns = [];
    error = '';
    notice = '';
    sourceMode = 'directory';
    workspace = projectRoot;
    selectedFiles = [];
    pendingFiles = [];
    inputsChanged = false;
    update();
  }

  void useSample() {
    if (!busy) {
      workspace = sampleWorkspace;
      sourceMode = 'directory';
      selectedFiles = [];
      pendingFiles = [];
      inputsChanged = true;
      update();
    }
  }

  void setWorkspace(String value) {
    if (busy) return;
    if (mediaMode) {
      error = '请添加一张图片或一个视频';
      update();
      return;
    }
    workspace = value;
    sourceMode = 'directory';
    selectedFiles = [];
    pendingFiles = [];
    inputsChanged = true;
    update();
    unawaited(savePreferences());
  }

  void addFiles(
    Iterable<String> paths, {
    Json? inspected,
    bool studio = false,
  }) {
    if (busy) return;
    final added = List<String>.from(paths);
    if (added.isEmpty) return;
    if (mediaMode || added.any(_video)) {
      if (cloudMediaMode &&
          !(added.length == 1 && _video(added.single)) &&
          (added.length > 6 || !added.every(_photo))) {
        error = '云端生图可选择 1–6 张 JPG、PNG 或 WebP 图片，或单独选择一个视频';
        update();
        return;
      }
      final multi =
          mediaMode &&
          (studio || studioMode || cloudMediaMode) &&
          added.length > 1;
      if (multi &&
          (added.length > 6 ||
              added.where(_video).length > 1 ||
              added.any((p) => !_photo(p) && !_video(p)))) {
        error = '商业精修可选择 1–6 份素材，最多一个视频';
        update();
        return;
      }
      if (!multi &&
          (added.length != 1 ||
              !(_video(added.single) || _photo(added.single)))) {
        error = '请一次添加一张 JPG、PNG、WebP 图片或一个 MP4、MOV、M4V、WebM、MKV 视频';
        update();
        return;
      }
      if (!mediaMode) {
        if (run != null ||
            groupChat ||
            persona != null ||
            selectedFiles.isNotEmpty ||
            useMcp ||
            useStatistics ||
            useFolder) {
          error = '请新建对话后添加视频，或在智能体中心选择自媒体创作助手';
          update();
          return;
        }
        final template = agentTemplates.firstWhere((t) => t['id'] == 'media');
        persona = _maps(template['members']).single;
      }
      final keepCloud = cloudMediaMode;
      if (!keepCloud) mediaOptions.remove('cloud');
      if (mediaOptions['kind'] == 'text' ||
          (added.any(_video) && mediaOptions['kind'] == 'image')) {
        mediaOptions = Json.from(defaultMedia);
        if (keepCloud) mediaOptions['cloud'] = true;
      }
      if (multi && !keepCloud) mediaOptions['editMode'] = 'studio';
      mediaOptions.remove('fromOriginal');
      mediaOptions.remove('region');
      if (added.any(_video) && mediaOptions['editMode'] == 'region') {
        mediaOptions.remove('editMode');
      }
      inspections.clear();
      selectedFiles = [];
      pendingFiles = [];
    }
    final next = <String>[];
    final seen = <String>{};
    for (final path in [...selectedFiles, ...added]) {
      final key = _fileKey(path);
      if (seen.add(key)) next.add(path);
    }
    final pendingKeys = [...pendingFiles, ...added].map(_fileKey).toSet();
    if (pendingKeys.length > 10) {
      error = '每次最多添加 10 个文件，请移除部分文件后重试';
      update();
      return;
    }
    if (next.isEmpty) return;
    if (next.length > 10) {
      // Preserve history on disk but keep this turn's input snapshot within the parser limit.
      next.removeWhere((p) => !pendingKeys.contains(_fileKey(p)));
      notice = '本轮仅解析新添加的附件，之前的文件和分析保留在历史轮次中';
    }
    pendingFiles = next
        .where((path) => pendingKeys.contains(_fileKey(path)))
        .toList();
    selectedFiles = next;
    for (final path in added) {
      if (inspected?[path] is Map && inspected?[path]['state'] != '待解析') {
        inspections[path] = inspected![path];
        continue;
      }
      inspections[path] = {'state': '待解析'};
      inspectFile(path);
    }
    inputsChanged = true;
    sourceMode = 'files';
    error = '';
    update();
  }

  void removeFile(String path) {
    if (busy) return;
    inspections.remove(path);
    final key = _fileKey(path);
    selectedFiles = selectedFiles
        .where((item) => _fileKey(item) != key)
        .toList();
    pendingFiles = pendingFiles.where((item) => _fileKey(item) != key).toList();
    inputsChanged = true;
    update();
  }

  String _fileKey(String path) =>
      Platform.isWindows ? path.toLowerCase() : path;

  void setMode(String value) {
    mode = value;
    update();
    unawaited(savePreferences());
  }

  void configure(Json value) {
    config = {...config, ...value};
    update();
    unawaited(savePreferences());
  }

  Future<Json> testConnection(
    Json draft, {
    bool generate = false,
    bool healthOnly = false,
  }) async {
    if (inferenceRoute == 'edge' && !localProfile(draft))
      return {'ok': false, 'summary': '仅本地隔离中，请先切换到智能路由或仅云端再测试外部服务'};
    if (!connected) return {'ok': false, 'summary': '本地执行服务尚未连接'};
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final completer = Completer<Json>();
    _requests[id] = completer;
    final key = _modelKey(draft);
    final revision = _modelRevision;
    send({
      'type': 'connection.test',
      'requestId': id,
      'config': draft,
      'generate': generate,
      if (generate && isImageConnection(draft)) 'confirmImageTest': true,
      if (healthOnly) 'healthOnly': true,
    });
    try {
      final result = await completer.future.timeout(
        Duration(
          seconds: generate && isImageConnection(draft)
              ? 190
              : draft['inferenceMode'] == 'local' && generate
              ? 150
              : 30,
        ),
      );
      if (!healthOnly &&
          !_disposed &&
          connected &&
          mode == 'rwkv' &&
          key == _modelKey(taskConfig) &&
          revision == _modelRevision) {
        _applyModelProbe(result, generate);
        update();
      }
      return result;
    } catch (_) {
      if (!healthOnly &&
          !_disposed &&
          connected &&
          key == _modelKey(taskConfig) &&
          revision == _modelRevision) {
        _setModelFailure('连接检查超时，请检查模型加载状态、网络与地址');
        update();
      }
      return {'ok': false, 'summary': '连接测试超时，请检查网络与地址'};
    } finally {
      _requests.remove(id);
    }
  }

  void _localModels(Json payload) {
    localModels = _maps(payload['models']);
    localModelState = Map<String, dynamic>.from(payload['state'] as Map? ?? {});
    localRuntimeAvailable = payload['runtimeAvailable'] == true;
  }

  Future<Json> _modelCommand(
    String type, {
    String? path,
    String? modelId,
  }) async {
    if (!connected) throw StateError('本地执行服务尚未连接');
    final id = 'model-${DateTime.now().microsecondsSinceEpoch}';
    final completer = Completer<Json>();
    _requests[id] = completer;
    send({'type': type, 'requestId': id, 'path': ?path, 'modelId': ?modelId});
    try {
      final response = await completer.future.timeout(
        const Duration(seconds: 200),
      );
      if (response['ok'] != true) {
        throw StateError(response['summary'] as String? ?? '模型操作失败');
      }
      return response;
    } finally {
      _requests.remove(id);
    }
  }

  Future<void> backendCommand(String type, {Json? options}) async {
    if (!connected) throw StateError('本地执行服务尚未连接');
    if (busy || backendOperation) throw StateError('请等待当前操作结束');
    backendOperation = true;
    final id = 'backend-${DateTime.now().microsecondsSinceEpoch}';
    final completer = Completer<Json>();
    _requests[id] = completer;
    update();
    send({'type': type, 'requestId': id, 'options': ?options});
    try {
      final response = await completer.future;
      if (response['ok'] != true)
        throw StateError(response['summary'] as String? ?? '后端操作失败');
      if (response['profile'] is Map)
        await saveConnection(
          Map<String, dynamic>.from(response['profile'] as Map),
        );
    } finally {
      _requests.remove(id);
      backendOperation = false;
      update();
    }
  }

  void cancelBackendOperation() => send({'type': 'backend.cancel'});

  Future<void> importLocalModel(String path) async {
    if (busy || localModelOperation) return;
    localModelOperation = true;
    update();
    try {
      final response = await _modelCommand('local.import', path: path);
      final model = Map<String, dynamic>.from(response['model'] as Map);
      await _loadLocalModel(model['id'] as String);
    } finally {
      localModelOperation = false;
      update();
    }
  }

  Future<void> _loadLocalModel(String id) async {
    final response = await _modelCommand('local.load', modelId: id);
    await saveConnection(Map<String, dynamic>.from(response['profile'] as Map));
  }

  Future<void> loadLocalModel(String id) async {
    if (busy || localModelOperation) return;
    localModelOperation = true;
    update();
    try {
      await _loadLocalModel(id);
    } finally {
      localModelOperation = false;
      update();
    }
  }

  Future<void> stopLocalModel() async {
    if (busy) return;
    final ownOperation = !localModelOperation;
    if (ownOperation) {
      localModelOperation = true;
      update();
    }
    try {
      await _modelCommand('local.stop');
    } finally {
      if (ownOperation) {
        localModelOperation = false;
        update();
      }
    }
  }

  Future<void> removeLocalModel(String id) async {
    if (busy || localModelOperation) return;
    localModelOperation = true;
    update();
    try {
      await _modelCommand('local.remove', modelId: id);
      await deleteConnection('gguf-$id');
    } finally {
      localModelOperation = false;
      update();
    }
  }

  void activateConnection(String id) {
    if (busy) return;
    final profile = connections.firstWhere((item) => item['id'] == id);
    if (connectionExecutionLocation(profile) == 'cloud') {
      if (offline) {
        error = '当前处于离线状态';
        update();
        return;
      }
      if (privateData || run?['privateData'] == true) {
        error = '敏感会话禁止切换云端';
        update();
        return;
      }
      if (isImageConnection(profile)) {
        cloudImageId = id;
      } else {
        cloudConnectionId = id;
        _loadComparison();
      }
      inferenceRoute = 'cloud';
      mode = 'rwkv';
      update();
      unawaited(savePreferences());
      return;
    }
    if (inferenceRoute == 'cloud') setInferenceRoute('edge');
    activeConnectionId = id;
    config = {...profile};
    mode = 'rwkv';
    update();
    unawaited(savePreferences());
  }

  Future<void> saveConnection(Json profile, {bool activate = true}) async {
    if (busy) return;
    if (activate &&
        profile['executionLocation'] == 'cloud' &&
        (privateData || run?['privateData'] == true)) {
      throw StateError('请在新会话中启用云端连接');
    }
    final value = Map<String, dynamic>.from(profile);
    value['id'] ??= DateTime.now().microsecondsSinceEpoch.toString();
    final id = value['id'] as String;
    final index = connections.indexWhere((item) => item['id'] == id);
    if (index < 0) {
      connections.add(value);
    } else {
      connections[index] = value;
    }
    if (!activate && id == cloudConnectionId) _loadComparison();
    if (id == cloudImageId && !isImageConnection(value)) cloudImageId = '';
    if (id == cloudConnectionId && isImageConnection(value))
      cloudConnectionId = '';
    if (activate) {
      if (value['executionLocation'] == 'cloud') {
        if (isImageConnection(value)) {
          cloudImageId = id;
        } else {
          cloudConnectionId = id;
          _loadComparison();
        }
        if (!offline) inferenceRoute = 'cloud';
      } else {
        if (inferenceRoute == 'cloud') setInferenceRoute('edge');
        activeConnectionId = id;
        config = {...value};
      }
      mode = 'rwkv';
    }
    await savePreferences();
    if (_preferencesError.isNotEmpty) throw StateError(_preferencesError);
    update();
  }

  Future<void> installDefaultConnection(Json profile) async {
    final version = (profile['version'] as num? ?? 1).toInt();
    if (_defaultConnectionVersion >= version) return;
    final value = Map<String, dynamic>.from(profile);
    final index = connections.indexWhere((item) => item['id'] == value['id']);
    if (index < 0) {
      connections.add(value);
    } else {
      connections[index] = value;
    }
    activeConnectionId = value['id'] as String;
    config = {...value};
    mode = 'rwkv';
    _defaultConnectionVersion = version;
    await savePreferences();
    update();
  }

  Future<void> deleteConnection(String id) async {
    if (busy || exhibition) return;
    connections.removeWhere((item) => item['id'] == id);
    if (cloudImageId == id) cloudImageId = '';
    prices.remove(id);
    prices.removeWhere((key, _) => key.startsWith('[${jsonEncode(id)},'));
    if (cloudConnectionId == id) {
      cloudConnectionId =
          connections
              .where(
                (item) =>
                    connectionExecutionLocation(item) == 'cloud' &&
                    !isImageConnection(item),
              )
              .firstOrNull?['id'] ??
          '';
      _loadComparison();
      if (cloudConnection == null) setInferenceRoute('edge');
    }
    try {
      await _secureStorage.delete(key: 'rwkvbuddy.connection.$id');
    } catch (_) {}
    if (activeConnectionId == id) {
      activeConnectionId = '';
      config = {
        'baseUrl': '',
        'model': '',
        'protocol': 'chat',
        'concurrency': 2,
      };
      mode = 'local';
    }
    await savePreferences();
    update();
  }

  File? get _preferences => dataRoot.isEmpty
      ? null
      : File(
          '${Directory(dataRoot).parent.path}${Platform.pathSeparator}settings.json',
        );
  Future<void> _loadPreferences() async {
    try {
      if (await _preferences?.exists() ?? false) {
        final saved = Map<String, dynamic>.from(
          jsonDecode(await _preferences!.readAsString()) as Map,
        );
        policies = Json.from(saved['policies'] ?? {});
        prices = Json.from(saved['prices'] ?? {});
        projects = Json.from(saved['projects'] ?? {});
        groupChat = saved['groupChat'] == true;
        autoLoadLocal = saved['autoLoadLocal'] != false;
        if (['zh', 'en', 'es', 'fr', 'ru'].contains(saved['uiLanguage']))
          uiLanguage = saved['uiLanguage'] as String;
        if ([
          'zh',
          'en',
          'es',
          'fr',
          'ru',
          'auto',
        ].contains(saved['responseLanguage']))
          responseLanguage = saved['responseLanguage'] as String;
        delegateToRwkv = saved['delegateToRwkv'] == true;
        if (['edge', 'cloud', 'hybrid'].contains(saved['inferenceRoute']))
          inferenceRoute = saved['inferenceRoute'] as String;
        cloudConnectionId =
            saved['cloudConnectionId'] as String? ?? 'rwkv-cloud-shenzhen';
        cloudImageId = saved['cloudImageId'] as String? ?? '';
        htmlPageCount = _resolveHtmlPageCount(saved['htmlPageCount']);
        htmlMaxCharacters = _resolveHtmlMaxCharacters(
          saved['htmlMaxCharacters'],
        );
        htmlBindData = saved['htmlBindData'] != false;
        if (saved['htmlLengthPolicyVersion'] != htmlLengthPolicyVersion &&
            htmlMaxCharacters == 12000) {
          htmlMaxCharacters = defaultHtmlMaxCharacters;
        }
        workerConnectionId = saved['workerConnectionId'] as String? ?? '';
        if (saved['prices'] == null && saved['usageComparison'] is Map) {
          prices[cloudConnectionId] = resolveUsageComparison(
            Json.from(saved['usageComparison']),
          );
        }
        expertLibrary = _maps(saved['expertLibrary']);
        toolFolder = saved['toolFolder'] as String? ?? '';
        mcpProfiles = Json.from(saved['mcpProfiles'] ?? {});
        toolUrl = saved['toolUrl'] as String? ?? '';
        installedTemplates = [];
        for (final item in _maps(saved['installedTemplates'])) {
          try {
            installedTemplates.add(parseAgentTemplate(item));
          } on FormatException {
            notice = '已跳过损坏的智能体模板';
          }
        }
        if (saved['team'] is Map) {
          team = Map<String, dynamic>.from(saved['team'] as Map);
        }
        _defaultConnectionVersion =
            (saved['defaultConnectionVersion'] as num? ?? 0).toInt();
        if (saved['config'] is Map) {
          config.addAll(Map<String, dynamic>.from(saved['config'] as Map));
        }
        connections = _maps(saved['connections']);
        // Older releases stored the active image model in the chat slot.
        if (connections.any(
          (p) => p['id'] == cloudConnectionId && isImageConnection(p),
        )) {
          if (cloudImageId.isEmpty) cloudImageId = cloudConnectionId;
          cloudConnectionId = '';
        }
        for (final profile in connections) {
          final id = profile['id'];
          if (prices[id] is Map) {
            final legacy = prices.remove(id);
            prices.putIfAbsent(
              jsonEncode([id, '${profile['model'] ?? ''}'.trim()]),
              () => legacy,
            );
          }
          if (profile['workerBatch'] == true) {
            profile['htmlRenderer'] = true;
            if (profile['name'] == 'RWKV 文字子任务') {
              profile['name'] = 'RWKV 网页生成';
            }
          }
          if (profile['workerBatch'] == true &&
              profile['workerTransport'] == null) {
            profile['workerTransport'] = 'chat';
            profile['workerConcurrency'] = 6;
            profile['concurrency'] = 6;
          }
          try {
            final secret = await _secureStorage.read(
              key: 'rwkvbuddy.connection.${profile['id']}',
            );
            if (secret != null) {
              profile.addAll(
                Map<String, dynamic>.from(jsonDecode(secret) as Map),
              );
            }
          } catch (_) {
            notice = '部分连接凭据无法从系统凭据库读取，请重新填写';
          }
        }
        _loadComparison();
        activeConnectionId = saved['activeConnectionId'] as String? ?? '';
        if (connections.isEmpty &&
            (config['baseUrl'] as String? ?? '').isNotEmpty) {
          connections = [
            {'id': 'migrated', 'name': '默认远端连接', ...config},
          ];
          activeConnectionId = 'migrated';
        }
        final active = connections.where(
          (item) => item['id'] == activeConnectionId,
        );
        if (active.isNotEmpty) config = {...active.first};
        if (['rwkv', 'local'].contains(saved['mode'])) {
          mode = saved['mode'] as String;
        }
        final path = saved['workspace'] as String?;
        if (path != null && await Directory(path).exists()) workspace = path;
        update();
      }
    } catch (_) {
      /* Invalid preferences never prevent startup. */
    }
  }

  Future<void> savePreferences() {
    if (exhibition || switchingExhibition) return Future.value();
    final file = _preferences;
    final safe = Map<String, dynamic>.from(config)
      ..removeWhere(
        (key, _) =>
            ['apiKey', 'accessId', 'accessSecret', 'headers'].contains(key),
      );
    final profiles = connections
        .map((profile) => Map<String, dynamic>.from(profile))
        .toList();
    final publicProfiles = profiles
        .map(
          (profile) => Map<String, dynamic>.from(profile)
            ..removeWhere(
              (key, _) => [
                'apiKey',
                'accessId',
                'accessSecret',
                'headers',
              ].contains(key),
            ),
        )
        .toList();
    final content = jsonEncode({
      'projects': projects,
      'policies': policies,
      'prices': prices,
      'workspace': workspace,
      'groupChat': groupChat,
      'uiLanguage': uiLanguage,
      'responseLanguage': responseLanguage,
      'autoLoadLocal': autoLoadLocal,
      'delegateToRwkv': delegateToRwkv,
      'inferenceRoute': inferenceRoute,
      'cloudConnectionId': cloudConnectionId,
      'cloudImageId': cloudImageId,
      'htmlPageCount': htmlPageCount,
      'htmlMaxCharacters': htmlMaxCharacters,
      'htmlLengthPolicyVersion': htmlLengthPolicyVersion,
      'htmlBindData': htmlBindData,
      'workerConnectionId': workerConnectionId,
      'usageComparison': usageComparison,
      'team': team,
      'expertLibrary': expertLibrary,
      'installedTemplates': installedTemplates,
      'toolFolder': toolFolder,
      'toolUrl': toolUrl,
      'mcpProfiles': mcpProfiles,
      'mode': mode,
      'config': safe,
      'connections': publicProfiles,
      'activeConnectionId': activeConnectionId,
      'defaultConnectionVersion': _defaultConnectionVersion,
    });
    return _preferencesWrite = _preferencesWrite.then((_) async {
      try {
        _preferencesError = '';
        for (final profile in profiles) {
          final secret = {
            for (final key in ['apiKey', 'accessId', 'accessSecret', 'headers'])
              key: profile[key],
          };
          await _secureStorage.write(
            key: 'rwkvbuddy.connection.${profile['id']}',
            value: jsonEncode(secret),
          );
        }
        await file?.writeAsString(content);
      } catch (_) {
        notice = '连接配置未能完整保存，请检查系统凭据库与数据目录权限';
        _preferencesError = notice;
        update();
      }
    });
  }

  Future<void> shutdown() async {
    _modelPoll?.cancel();
    _modelRevision++;
    connected = false;
    for (final request in _requests.values) {
      if (!request.isCompleted)
        request.complete({'ok': false, 'summary': '本地执行服务已停止'});
    }
    _requests.clear();
    final process = _process;
    if (process == null) return;
    _process = null;
    try {
      process.stdin.writeln(jsonEncode({'type': 'shutdown'}));
      await process.stdin.flush();
      await process.exitCode.timeout(const Duration(seconds: 12));
    } catch (_) {
      process.kill();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(shutdown());
    super.dispose();
  }
}
