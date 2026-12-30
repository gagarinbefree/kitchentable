import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'localization.dart';
import 'room_transport.dart';

class ContactReviewCard extends StatefulWidget {
  const ContactReviewCard({
    required this.review,
    required this.decide,
    super.key,
  });

  final ContactReview review;
  final Future<void> Function(String id, bool approve) decide;

  @override
  State<ContactReviewCard> createState() => _ContactReviewCardState();
}

class _ContactReviewCardState extends State<ContactReviewCard> {
  Timer? _timer;
  bool _sending = false;
  bool _failed = false;
  String? _result;

  Duration get _remaining => widget.review.expiresAt.difference(DateTime.now());
  String get _status {
    if (widget.review.status != 'pending') return widget.review.status;
    return _result ?? (_remaining <= Duration.zero ? 'expired' : 'pending');
  }

  @override
  void initState() {
    super.initState();
    if (_status == 'pending') {
      _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (_status != 'pending') timer.cancel();
        setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _decide(bool approve) async {
    if (_sending || _status != 'pending') return;
    setState(() {
      _sending = true;
      _failed = false;
    });
    try {
      await widget.decide(widget.review.id, approve);
      if (mounted) setState(() => _result = approve ? 'approved' : 'rejected');
    } on Exception {
      if (mounted) {
        setState(() {
          _sending = false;
          _failed = true;
        });
      }
    }
  }

  String _countdown() {
    final left = _remaining;
    String two(int value) => (value % 60).toString().padLeft(2, '0');
    return strings.timeLeft(
      left.inHours,
      two(left.inMinutes),
      two(left.inSeconds),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final status = _status;
    final review = widget.review;
    return Card.outlined(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.admin_panel_settings_outlined,
                  color: colors.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    context.strings.contactRequest,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(context.strings.contactPair(review.requester, review.target)),
            const SizedBox(height: 8),
            Text(
              switch (status) {
                'approved' => context.strings.contactRequestApproved,
                'rejected' => context.strings.contactRequestDeclined,
                'pending' => _countdown(),
                _ => context.strings.requestExpired,
              },
              style: theme.textTheme.bodyMedium?.copyWith(
                color: status == 'rejected' ? colors.error : colors.primary,
              ),
            ),
            if (status == 'pending') ...[
              if (_failed)
                Text(
                  context.strings.couldNotSubmitYourDecisionTryAgain,
                  style: TextStyle(color: colors.error),
                ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  FilledButton.icon(
                    onPressed: _sending ? null : () => _decide(true),
                    icon: const Icon(Icons.check),
                    label: Text(context.strings.approve),
                  ),
                  OutlinedButton.icon(
                    onPressed: _sending ? null : () => _decide(false),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: colors.error,
                    ),
                    icon: const Icon(Icons.close),
                    label: Text(context.strings.decline),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
