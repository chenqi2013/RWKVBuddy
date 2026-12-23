import 'dart:convert';
import 'dart:io';

typedef Json = Map<String, dynamic>;

// Data-only packages. The runtime only receives the selected persona or team.
Json parseAgentTemplate(Object? raw) {
  if (raw is! Json || raw['version'] != 1) {
    throw const FormatException('需要版本 1 的模板 JSON');
  }
  String field(Json object, String key, int max) {
    final value = object[key];
    if (value is! String || value.trim().isEmpty || value.length > max) {
      throw FormatException('$key 需要 1–$max 个字符');
    }
    return value.trim();
  }

  final id = field(raw, 'id', 32);
  final mode = raw['mode'];
  final members = raw['members'];
  if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(id) ||
      !['single', 'assigned', 'parallel', 'sequential'].contains(mode) ||
      members is! List ||
      members.isEmpty ||
      members.length > 6 ||
      mode == 'single' && members.length != 1) {
    throw const FormatException('模板标识、工作模式或成员数量不正确');
  }
  final names = {'全体', '主持人'};
  final roles = <Json>[];
  for (final member in members) {
    if (member is! Json) throw const FormatException('成员格式不正确');
    final name = field(member, 'name', 20);
    if (!names.add(name) || RegExp(r'[\s@，。！？、:：;；]').hasMatch(name)) {
      throw const FormatException('角色重名或名称包含分隔符');
    }
    roles.add({
      'id': 'hub_${id}_${roles.length}',
      'name': name,
      'prompt': field(member, 'prompt', 1200),
      'icon': 'person',
    });
  }
  return {
    'id': id,
    'version': 1,
    'name': field(raw, 'name', 40),
    'industry': field(raw, 'industry', 16),
    'description': field(raw, 'description', 160),
    'starter': field(raw, 'starter', 800),
    'mode': mode,
    'members': roles,
  };
}

Json templateTeam(Json template) => {
  'name': template['name'],
  'description': template['description'],
  'speakingMode': template['mode'],
  'members': template['members'],
};

const maxTemplateBytes = 65536;
Json decodeAgentTemplate(List<int> bytes) {
  if (bytes.length > maxTemplateBytes) {
    throw const FormatException('模板超过 64 KB');
  }
  return parseAgentTemplate(jsonDecode(utf8.decode(bytes)));
}

Future<Json> downloadAgentTemplate(String address) async {
  final uri = Uri.tryParse(address.trim());
  if (uri == null ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      !(uri.scheme == 'https' ||
          uri.scheme == 'http' &&
              ['localhost', '127.0.0.1', '::1'].contains(uri.host))) {
    throw const FormatException('请使用 HTTPS 或本机 HTTP 模板地址');
  }
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  Future<Json> read() async {
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    final response = await request.close();
    if (response.statusCode != 200) {
      throw HttpException('下载失败 HTTP ${response.statusCode}');
    }
    final bytes = <int>[];
    await for (final chunk in response) {
      if (bytes.length + chunk.length > maxTemplateBytes) {
        throw const FormatException('模板超过 64 KB');
      }
      bytes.addAll(chunk);
    }
    return decodeAgentTemplate(bytes);
  }

  try {
    return await read().timeout(const Duration(seconds: 20));
  } finally {
    client.close(force: true);
  }
}

final agentTemplates = <Json>[
  {
    'id': 'retail',
    'industry': '零售',
    'name': '门店经营顾问',
    'description': '从销售和库存发现问题，给店长一份可执行的补货清单。',
    'mode': 'single',
    'starter': '请根据本月门店销售和库存数据，按品类分析动销、缺货风险和补货优先级。',
    'members': [
      {
        'name': '门店经营顾问',
        'prompt': '结合销量、可用库存、在途和到货周期，按门店和品类列出缺货与滞销风险，给出行动优先级。缺字段时先说明缺口，不猜测库存。',
      },
    ],
  },
  {
    'id': 'media',
    'industry': '自媒体',
    'name': '自媒体创作助手',
    'description': '直接输入文字在本机生成图片，或上传图片连续改图。也能分析视频、撰写文案、制作封面和海报、自动剪辑。',
    'mode': 'single',
    'starter': '生成一张薄荷绿色手机的产品海报，深色背景，柔和的玫瑰金光环，镜面倒影。',
    'members': [
      {
        'name': '自媒体创作助手',
        'prompt': '按要求重绘参考图，或根据视频画面提炼亮点与发布文案，选择清晰的主图和精彩片段，保留产品真实外观。',
      },
    ],
  },
  {
    'id': 'factory',
    'industry': '制造',
    'name': '生产计划员',
    'description': '梳理交期、产能和缺料风险，输出排产建议。',
    'mode': 'single',
    'starter': '请根据订单交期、现有产能和物料库存，列出本周排产顺序与需协调事项。',
    'members': [
      {
        'name': '生产计划员',
        'prompt': '按订单核对数量、交期、工时和物料到位情况。先给出瓶颈与影响订单，再列出优先级、排产依据和需要确认的假设。',
      },
    ],
  },
  {
    'id': 'expo',
    'industry': '会展',
    'name': '展会接待顾问',
    'description': '快速了解观众所在行业，生成有针对性的演示方案。',
    'mode': 'single',
    'starter': '请先了解观众的行业和工作痛点，再为我设计一个三分钟的现场演示。',
    'members': [
      {
        'name': '展会接待顾问',
        'prompt': '用一个简短问题了解来访者场景。给出演示开场、可操作的任务、可见结果和后续问题。明确标出模拟数据，不虚构产品能力。',
      },
    ],
  },
  {
    'id': 'finance',
    'industry': '财务',
    'name': '月度经营复盘',
    'description': '统一财务口径，分析区域波动，核对结论并汇总经营建议。',
    'mode': 'sequential',
    'starter': '请复盘最近一个月的经营情况，按区域汇总营收、成本、毛利率，定位异常并列出建议。',
    'members': [
      {'name': '财务口径专员', 'prompt': '确认月份、币种、字段、含税口径与重复记录。列出可汇总范围和无法直接相加的项目。'},
      {
        'name': '经营归因师',
        'prompt': '承接上一步口径，按月份和区域汇总收入、成本、毛利率。对比同期和上期，追溯异常客户或产品。',
      },
      {'name': '经营复核员', 'prompt': '核对前两步的行列合计、分母和来源。区分已经核实的原因和推测，给出管理层可执行的动作。'},
    ],
  },
  {
    'id': 'supply',
    'industry': '采购',
    'name': '供应商比选',
    'description': '并行比较报价、交期和履约风险，形成采购决策表。',
    'mode': 'parallel',
    'starter': '请对比供应商报价和交货条件，给出选择建议和待确认清单。',
    'members': [
      {'name': '采购成本专员', 'prompt': '按相同规格、税费、物流和数量口径比较总成本，标注不可比项。'},
      {'name': '交付评估员', 'prompt': '评估交期、质保、验收与供应连续性，标注证据和待确认问题。'},
    ],
  },
  {
    'id': 'service',
    'industry': '客服',
    'name': '客户反馈闭环',
    'description': '归类问题、评估影响、拟定客户回复和跟进计划。',
    'mode': 'sequential',
    'starter': '请分析客户反馈，按影响程度归类并起草回复和后续跟进计划。',
    'members': [
      {'name': '客户洞察员', 'prompt': '按产品、渠道和问题聚类去重，列出频次、影响和典型反馈，避免展示客户个人信息。'},
      {
        'name': '服务运营员',
        'prompt': '根据上一步归类给出分级处置建议、回复草稿及跟进节点。不承诺未经批准的赔偿，不发送消息。',
      },
    ],
  },
].map((item) => parseAgentTemplate({'version': 1, ...item})).toList();
