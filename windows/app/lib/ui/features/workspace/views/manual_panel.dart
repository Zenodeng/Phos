import 'package:flutter/material.dart';

import '../../../../data/services/localization_service.dart';
import '../../../../domain/models/parameter_schema.dart';
import '../../../core/workspace_tokens.dart';
import '../view_models/workspace_view_model.dart';
import 'camera_card_panel.dart';
import 'glass_sheets.dart';
import 'update_panel.dart';
import 'utility_panel.dart';

void showWindowsManual(BuildContext context, WorkspaceViewModel vm) {
  showUtilityPanel<void>(context, _ManualPanel(vm: vm, workspace: context));
}

enum _ManualTopic {
  browse(Icons.grid_view_outlined, '选片', '打开照片文件夹后，在网格中查看照片。可同时保留多个精确星级筛选。', [
    ('Ctrl+1', '切换到选片'),
    ('G', '在网格与单张预览之间切换'),
    ('0–5 · P · X', '评星、标记或淘汰当前照片'),
  ]),
  edit(Icons.tune_rounded, '编辑', '双击网格照片进入编辑。胶片条会按横竖画幅停靠，也可在更多菜单里手动指定。', [
    ('Ctrl+2', '切换到编辑'),
    ('R', '进入裁剪'),
    ('Ctrl+Z / Ctrl+Shift+Z', '撤销或重做'),
  ]),
  color(
    Icons.palette_outlined,
    '色彩与 LUT',
    '在色彩面板调整 HSL 和曲线，或在胶片 CLUT 中选择和导入 LUT。',
    [('Shift+S', '开启或关闭软打样')],
  ),
  geometry(Icons.crop_rounded, '裁剪与透视', '使用裁剪、拉直和透视工具调整构图。按 Esc 可退出当前画布工具。', [
    ('R', '进入裁剪'),
  ]),
  masks(Icons.layers_outlined, '蒙版', '在右侧选择蒙版，创建线性渐变、径向渐变或画笔蒙版。蒙版手柄在蒙版页中显示。', [
    ('Esc', '退出当前画布工具'),
    ('\\', '切换原图与调整后'),
  ]),
  ai(Icons.auto_awesome_outlined, '端侧 AI', '打开原生 AI 工作台，查看本机模型状态和调整建议。', []),
  export(
    Icons.ios_share,
    '导出与旁档',
    '使用导出生成修好的照片。右键选择 Adobe XMP 旁档可另存兼容的调整与元数据。',
    [('Ctrl+E', '导出当前照片'), ('XMP', '使用照片右键菜单保存旁档')],
  ),
  card(
    Icons.sd_card_outlined,
    '相机存储卡',
    '插入存储卡后打开导入面板。可只读选片，或按日期和星级复制照片到电脑。',
    [],
  ),
  update(
    Icons.system_update_alt,
    '应用更新',
    '从更多菜单检查 Windows 版本。下载并校验以后，可更新并重启。',
    [],
  );

  final IconData icon;
  final String label;
  final String help;
  final List<(String, String)> shortcuts;
  const _ManualTopic(this.icon, this.label, this.help, this.shortcuts);
}

enum _ManualPage {
  workspace('界面图解'),
  search('功能速查'),
  workflows('实战流程'),
  shortcuts('快捷键');

  final String label;
  const _ManualPage(this.label);
}

const _workflows = [
  (
    '从存储卡到选片',
    ['插入存储卡，在更多菜单打开「从存储卡导入」。', '筛选星级或保护照片，再选中需要的原片。', '选择本地文件夹和目录结构，复制后打开照片。'],
  ),
  (
    '从编辑到交付',
    [
      '在选片网格双击照片，进入编辑。',
      '调整明暗和色彩，检查裁剪和局部蒙版。',
      '用 Ctrl+E 导出成片。需要跨软件交接时，另存 Adobe XMP。',
    ],
  ),
];

class _ManualPanel extends StatefulWidget {
  final WorkspaceViewModel vm;
  final BuildContext workspace;
  const _ManualPanel({required this.vm, required this.workspace});

  @override
  State<_ManualPanel> createState() => _ManualPanelState();
}

class _ManualPanelState extends State<_ManualPanel> {
  _ManualTopic topic = _ManualTopic.browse;
  _ManualPage page = _ManualPage.workspace;
  final search = TextEditingController();
  final completed = <String>{};

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  void showInspector(WorkspaceViewModel vm, InspectorCategory category) {
    vm.setWorkspaceMode(WorkspaceMode.edit);
    if (!vm.inspectorVisible) vm.toggleInspectorVisible();
    vm.setActiveCategory(category);
  }

  void jump(_ManualTopic topic) {
    final vm = widget.vm;
    final workspace = widget.workspace;
    Navigator.pop(context);
    switch (topic) {
      case _ManualTopic.browse:
        vm.setWorkspaceMode(WorkspaceMode.browse);
      case _ManualTopic.edit:
        vm.setWorkspaceMode(WorkspaceMode.edit);
      case _ManualTopic.color:
        showInspector(vm, InspectorCategory.color);
      case _ManualTopic.geometry:
        showInspector(vm, InspectorCategory.geometry);
      case _ManualTopic.masks:
        showInspector(vm, InspectorCategory.masks);
      case _ManualTopic.ai:
        if (workspace.mounted) showNativeAiGlassSheet(workspace, vm);
      case _ManualTopic.card:
        if (workspace.mounted) showCameraCardPanel(workspace, vm);
      case _ManualTopic.update:
        if (workspace.mounted) showWindowsUpdatePanel(workspace, vm);
      case _ManualTopic.export:
        if (workspace.mounted && vm.hasPhoto)
          showExportGlassSheet(workspace, vm);
    }
  }

  bool canJump(_ManualTopic topic) {
    if (topic == _ManualTopic.export) return widget.vm.hasPhoto;
    if (!widget.vm.isReadingCard) return true;
    return switch (topic) {
      _ManualTopic.edit ||
      _ManualTopic.color ||
      _ManualTopic.geometry ||
      _ManualTopic.masks ||
      _ManualTopic.ai => false,
      _ => true,
    };
  }

  Widget shortcutRows(_ManualTopic topic, bool dark) {
    return Column(
      children: [
        for (final (key, description) in topic.shortcuts)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              children: [
                SizedBox(
                  width: 154,
                  child: Text(
                    key,
                    style: TextStyle(
                      color: WorkspaceTokens.secondaryText(dark),
                      fontSize: 12,
                    ),
                  ),
                ),
                Expanded(child: Text(tr(description))),
              ],
            ),
          ),
      ],
    );
  }

  Widget topicText(_ManualTopic topic, bool dark) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(topic.icon, color: WorkspaceTokens.gold, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                tr(topic.label),
                style: const TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 11),
        Text(tr(topic.help), style: const TextStyle(height: 1.5, fontSize: 14)),
        const SizedBox(height: 15),
        shortcutRows(topic, dark),
      ],
    );
  }

  Widget workspacePage(bool dark, Duration motion) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 202,
          child: ListView(
            padding: const EdgeInsets.all(9),
            children: [
              for (final section in _ManualTopic.values)
                ListTile(
                  dense: true,
                  horizontalTitleGap: 10,
                  leading: Icon(section.icon, size: 17),
                  selected: topic == section,
                  selectedColor: WorkspaceTokens.primaryText(dark),
                  selectedTileColor: WorkspaceTokens.hairline(dark),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(6),
                  ),
                  title: Text(tr(section.label)),
                  onTap: () => setState(() => topic = section),
                ),
            ],
          ),
        ),
        VerticalDivider(width: 1, color: WorkspaceTokens.hairline(dark)),
        Expanded(
          child: AnimatedSwitcher(
            duration: motion,
            child: SingleChildScrollView(
              key: ValueKey(topic),
              padding: const EdgeInsets.all(22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  diagram(dark),
                  const SizedBox(height: 20),
                  topicText(topic, dark),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget diagram(bool dark) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: WorkspaceTokens.wellFill(dark),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: WorkspaceTokens.hairline(dark)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Column(
          children: [
            diagramButton(_ManualTopic.browse, '顶部工具栏'),
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: diagramButton(_ManualTopic.edit, '中央画布'),
                ),
                Expanded(
                  flex: 2,
                  child: diagramButton(_ManualTopic.color, '右侧调整面板'),
                ),
              ],
            ),
            diagramButton(_ManualTopic.masks, '蒙版工具'),
          ],
        ),
      ),
    );
  }

  Widget diagramButton(_ManualTopic section, String label) {
    return SizedBox(
      width: double.infinity,
      child: TextButton.icon(
        icon: Icon(section.icon, size: 16),
        style: TextButton.styleFrom(
          backgroundColor: topic == section
              ? WorkspaceTokens.goldMuted
              : Colors.transparent,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        ),
        onPressed: () => setState(() => topic = section),
        label: Text(tr(label), textAlign: TextAlign.center),
      ),
    );
  }

  Widget searchPage() {
    final query = search.text.trim().toLowerCase();
    final matches = _ManualTopic.values.where(
      (item) => [
        item.label,
        tr(item.label),
        tr(item.help),
        for (final (key, description) in item.shortcuts) ...[
          key,
          tr(description),
        ],
      ].any((value) => value.toLowerCase().contains(query)),
    );
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 10, 18, 4),
          child: TextField(
            controller: search,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: tr('搜索功能或快捷键'),
              isDense: true,
            ),
          ),
        ),
        Expanded(
          child: matches.isEmpty
              ? Center(child: Text(tr('没有匹配的功能')))
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    for (final item in matches)
                      ListTile(
                        leading: Icon(item.icon),
                        title: Text(tr(item.label)),
                        subtitle: Text(tr(item.help)),
                        trailing: IconButton(
                          tooltip: tr('打开工具'),
                          icon: const Icon(Icons.arrow_outward, size: 19),
                          onPressed: canJump(item) ? () => jump(item) : null,
                        ),
                        onTap: () => setState(() {
                          topic = item;
                          page = _ManualPage.workspace;
                        }),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget workflowPage() {
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        for (final (title, steps) in _workflows) ...[
          Text(
            tr(title),
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
          ),
          for (final step in steps)
            CheckboxListTile(
              dense: true,
              title: Text(tr(step)),
              value: completed.contains(step),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              onChanged: (value) => setState(() {
                if (value == true) {
                  completed.add(step);
                } else {
                  completed.remove(step);
                }
              }),
            ),
          const SizedBox(height: 14),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    final body = switch (page) {
      _ManualPage.workspace => workspacePage(dark, duration),
      _ManualPage.search => searchPage(),
      _ManualPage.workflows => workflowPage(),
      _ManualPage.shortcuts => ListView(
        padding: const EdgeInsets.all(22),
        children: [
          for (final item in _ManualTopic.values.where(
            (item) => item.shortcuts.isNotEmpty,
          )) ...[
            Text(
              tr(item.label),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            shortcutRows(item, dark),
            const SizedBox(height: 16),
          ],
        ],
      ),
    };
    return UtilityPanel(
      title: tr('交互式手册'),
      icon: Icons.menu_book_outlined,
      width: 790,
      height: 590,
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 16),
            child: SegmentedButton<_ManualPage>(
              segments: [
                for (final view in _ManualPage.values)
                  ButtonSegment(value: view, label: Text(tr(view.label))),
              ],
              selected: {page},
              showSelectedIcon: false,
              style: ButtonStyle(
                side: WidgetStatePropertyAll(
                  BorderSide(color: WorkspaceTokens.hairline(dark)),
                ),
                foregroundColor: WidgetStatePropertyAll(
                  WorkspaceTokens.primaryText(dark),
                ),
                backgroundColor: WidgetStateProperty.resolveWith(
                  (states) => states.contains(WidgetState.selected)
                      ? WorkspaceTokens.goldMuted
                      : Colors.transparent,
                ),
              ),
              onSelectionChanged: (next) => setState(() => page = next.single),
            ),
          ),
          Divider(height: 1, color: WorkspaceTokens.hairline(dark)),
          Expanded(
            child: AnimatedSwitcher(
              duration: duration,
              child: KeyedSubtree(key: ValueKey(page), child: body),
            ),
          ),
        ],
      ),
      footer: page != _ManualPage.workspace
          ? null
          : Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                onPressed: canJump(topic) ? () => jump(topic) : null,
                child: Text(
                  tr(
                    topic == _ManualTopic.card ||
                            topic == _ManualTopic.update ||
                            topic == _ManualTopic.ai
                        ? '打开工具'
                        : '在工作区查看',
                  ),
                ),
              ),
            ),
    );
  }
}
