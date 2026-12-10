import 'package:flutter/material.dart';

import '../../../../data/services/localization_service.dart';
import '../../../core/workspace_tokens.dart';

Future<T?> showUtilityPanel<T>(BuildContext context, Widget child) {
  final reduced = MediaQuery.disableAnimationsOf(context);
  return showGeneralDialog<T>(
    context: context,
    barrierLabel: tr('关闭'),
    barrierDismissible: true,
    barrierColor: Colors.black54,
    transitionDuration: reduced
        ? Duration.zero
        : const Duration(milliseconds: 180),
    pageBuilder: (_, _, _) => child,
    transitionBuilder: (_, animation, _, child) {
      final eased = animation.drive(CurveTween(curve: Curves.easeOutCubic));
      return FadeTransition(
        opacity: eased,
        child: SlideTransition(
          position: Tween(
            begin: const Offset(0, 0.015),
            end: Offset.zero,
          ).animate(eased),
          child: child,
        ),
      );
    },
  );
}

class UtilityPanel extends StatelessWidget {
  final String title;
  final IconData icon;
  final double width;
  final double height;
  final bool busy;
  final Widget body;
  final Widget? footer;

  const UtilityPanel({
    super.key,
    required this.title,
    required this.icon,
    required this.width,
    required this.height,
    required this.body,
    this.footer,
    this.busy = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final frame = WorkspaceTokens.hairline(dark);
    return PopScope(
      canPop: !busy,
      child: Dialog(
        backgroundColor: WorkspaceTokens.chrome(dark),
        insetPadding: const EdgeInsets.all(20),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: frame),
        ),
        child: Theme(
          data: theme.copyWith(
            textButtonTheme: TextButtonThemeData(
              style: TextButton.styleFrom(
                foregroundColor: WorkspaceTokens.primaryText(dark),
              ),
            ),
            outlinedButtonTheme: OutlinedButtonThemeData(
              style: OutlinedButton.styleFrom(
                foregroundColor: WorkspaceTokens.primaryText(dark),
              ),
            ),
          ),
          child: SizedBox(
            width: width,
            height: height,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 8, 8),
                  child: Row(
                    children: [
                      Icon(
                        icon,
                        size: 18,
                        color: WorkspaceTokens.secondaryText(dark),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          title,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: tr('关闭'),
                        onPressed: busy ? null : () => Navigator.pop(context),
                        icon: const Icon(Icons.close, size: 17),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: frame),
                Expanded(child: body),
                if (footer != null) ...[
                  Divider(height: 1, color: frame),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
                    child: footer!,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
