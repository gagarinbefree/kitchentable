import 'package:material_ui/material_ui.dart';

import 'avatars.dart';

class ConversationHeader extends StatelessWidget
    implements PreferredSizeWidget {
  const ConversationHeader({
    required this.title,
    required this.icon,
    required this.avatar,
    required this.actions,
    this.subtitle,
    super.key,
  });

  final String title;
  final IconData icon;
  final AvatarId avatar;
  final String? subtitle;
  final List<Widget> actions;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight + 1);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final narrow = MediaQuery.sizeOf(context).width < 320;
    return AppBar(
      automaticallyImplyLeading: false,
      leading: Navigator.of(context).canPop() ? const BackButton() : null,
      leadingWidth: kMinInteractiveDimension,
      centerTitle: false,
      titleSpacing: 0,
      title: Row(
        children: [
          Avatar(
            avatar,
            size: narrow ? 28 : 40,
            fallback: CircleAvatar(
              radius: narrow ? 14 : 20,
              backgroundColor: theme.colorScheme.primaryContainer,
              child: Icon(
                icon,
                size: narrow ? 18 : 24,
                color: theme.colorScheme.onPrimaryContainer,
              ),
            ),
          ),
          SizedBox(width: narrow ? 6 : 12),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: narrow
                      ? theme.textTheme.titleSmall
                      : theme.textTheme.titleLarge,
                ),
                if (subtitle case final status?)
                  Text(
                    status,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
              ],
            ),
          ),
        ],
      ),
      actions: actions,
      bottom: const PreferredSize(
        preferredSize: Size.fromHeight(1),
        child: Divider(height: 1),
      ),
    );
  }
}
