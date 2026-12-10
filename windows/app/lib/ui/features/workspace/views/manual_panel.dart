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
  masks(Icons.layers_outlined, '蒙版', '在右侧选择蒙版，创建线性渐变、径向渐变或画笔蒙版。蒙版手柄在蒙版页中显示。', [
    ('Esc', '退出当前画布工具'),
    ('\\', '切换原图与调整后'),
  ]),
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

class _ManualPanel extends StatefulWidget {
  final WorkspaceViewModel vm;
  final BuildContext workspace;
  const _ManualPanel({required this.vm, required this.workspace});

  @override
  State<_ManualPanel> createState() => _ManualPanelState();
}

class _ManualPanelState extends State<_ManualPanel> {
  _ManualTopic topic = _ManualTopic.browse;

  void jump() {
    final vm = widget.vm;
    final workspace = widget.workspace;
    Navigator.pop(context);
    switch (topic) {
      case _ManualTopic.browse:
        vm.setWorkspaceMode(WorkspaceMode.browse);
      case _ManualTopic.edit:
        vm.setWorkspaceMode(WorkspaceMode.edit);
      case _ManualTopic.masks:
        vm.setWorkspaceMode(WorkspaceMode.edit);
        if (!vm.inspectorVisible) vm.toggleInspectorVisible();
        vm.setActiveCategory(InspectorCategory.masks);
      case _ManualTopic.card:
        if (workspace.mounted) showCameraCardPanel(workspace, vm);
      case _ManualTopic.update:
        if (workspace.mounted) showWindowsUpdatePanel(workspace, vm);
      case _ManualTopic.export:
        if (workspace.mounted && vm.hasPhoto)
          showExportGlassSheet(workspace, vm);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final canJump =
        (topic != _ManualTopic.export || widget.vm.hasPhoto) &&
        !(widget.vm.isReadingCard &&
            (topic == _ManualTopic.edit || topic == _ManualTopic.masks));
    return UtilityPanel(
      title: tr('交互式手册'),
      icon: Icons.menu_book_outlined,
      width: 705,
      height: 455,
      body: Row(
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
              duration: reduce
                  ? Duration.zero
                  : const Duration(milliseconds: 180),
              child: SingleChildScrollView(
                key: ValueKey(topic),
                padding: const EdgeInsets.all(22),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(topic.icon, color: WorkspaceTokens.gold, size: 20),
                        const SizedBox(width: 10),
                        Text(
                          tr(topic.label),
                          style: const TextStyle(
                            fontSize: 21,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 11),
                    Text(
                      tr(topic.help),
                      style: const TextStyle(height: 1.5, fontSize: 14),
                    ),
                    const SizedBox(height: 15),
                    for (final (key, description) in topic.shortcuts)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 155,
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
                ),
              ),
            ),
          ),
        ],
      ),
      footer: Align(
        alignment: Alignment.centerRight,
        child: FilledButton(
          onPressed: canJump ? jump : null,
          child: Text(
            tr(
              topic == _ManualTopic.card || topic == _ManualTopic.update
                  ? '打开工具'
                  : '在工作区查看',
            ),
          ),
        ),
      ),
    );
  }
}
