part of 'add_expense_sheet.dart';

// The sheet's small building blocks: drag handle, chips, category tiles,
// the paste-SMS dialog and the recurring-rule banner.

class _DragHandle extends StatelessWidget {
  const _DragHandle();

  @override
  Widget build(BuildContext context) {
    // Nothing to drag when the sheet is a dialog.
    if (SheetPresentation.isDialog(context)) return const SizedBox(height: 4);
    return Center(
      child: Container(
        margin: const EdgeInsets.only(top: 10),
        width: 40,
        height: 4,
        decoration: BoxDecoration(
          color: AppColors.textTertiary.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }
}

/// Pill chip that animates its fill and border when toggled.
class _SelectChip extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool selected;
  final Color? color;
  final VoidCallback onTap;

  const _SelectChip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final accent = color ?? AppColors.primary;
    final fg = selected ? accent : AppColors.textPrimary;
    return TapScale(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? accent.withValues(alpha: 0.12) : AppColors.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected
                ? accent.withValues(alpha: 0.6)
                : AppColors.textTertiary.withValues(alpha: 0.25),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 16, color: fg),
              const SizedBox(width: 6),
            ],
            Text(
              label,
              style: AppTextStyles.bodySm.copyWith(
                color: fg,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CategoryTile extends StatelessWidget {
  final Category category;
  final bool selected;
  final VoidCallback onTap;

  const _CategoryTile({
    required this.category,
    required this.selected,
    required this.onTap,
  });

  /// Wraps at spaces only: a single long word ("Entertainment") shrinks to
  /// fit on one line instead of breaking mid-word on narrow phones.
  Widget _label(Color color) {
    final style = AppTextStyles.label.copyWith(
      fontSize: 10.5,
      height: 1.25,
      letterSpacing: 0.1,
      color: selected ? color : AppColors.textSecondary,
      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
    );
    if (!category.name.contains(' ')) {
      return Align(
        alignment: Alignment.topCenter,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(category.name, maxLines: 1, style: style),
        ),
      );
    }
    return Text(
      category.name,
      maxLines: 2,
      textAlign: TextAlign.center,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
  }

  @override
  Widget build(BuildContext context) {
    final color = category.colorValue;
    return TapScale(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.fromLTRB(4, 10, 4, 8),
        decoration: BoxDecoration(
          color: selected ? color.withValues(alpha: 0.12) : Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected ? color.withValues(alpha: 0.7) : Colors.transparent,
            width: 1.5,
          ),
        ),
        child: Column(
          children: [
            AnimatedScale(
              scale: selected ? 1.08 : 1.0,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutBack,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: selected ? color : color.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  category.iconData,
                  color: selected ? Colors.white : color,
                  size: 22,
                ),
              ),
            ),
            const SizedBox(height: 6),
            // Fixed two-line slot keeps every tile in a row the same height.
            SizedBox(height: 28, child: _label(color)),
          ],
        ),
      ),
    );
  }
}

/// A box to paste a bank or UPI message into, showing what was understood.
class _SmsDialog extends StatefulWidget {
  final String initial;
  const _SmsDialog({required this.initial});

  @override
  State<_SmsDialog> createState() => _SmsDialogState();
}

class _SmsDialogState extends State<_SmsDialog> {
  late final _text = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sms = parseBankSms(_text.text);
    return AlertDialog(
      title: const Text('Paste a bank SMS'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _text,
              autofocus: true,
              minLines: 3,
              maxLines: 6,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                hintText:
                    'e.g. Rs.450 debited from A/c XX1234 to VPA '
                    'swiggy@icici…',
              ),
            ),
            const SizedBox(height: 10),
            Text(
              sms == null
                  ? (_text.text.trim().isEmpty
                        ? 'The amount, merchant and date are filled in for you.'
                        : 'No amount found yet.')
                  : '${sms.type == TxnType.income ? 'Received' : 'Spent'} '
                        '${formatRupees(sms.amount)}'
                        '${sms.merchant == null ? '' : ' · ${sms.merchant}'}'
                        '${sms.categoryName == null ? '' : ' · ${sms.categoryName}'}',
              style: AppTextStyles.bodySm.copyWith(
                color: sms == null
                    ? AppColors.textSecondary
                    : AppColors.textPrimary,
                fontWeight: sms == null ? null : FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: sms == null
              ? null
              : () => Navigator.pop(context, _text.text),
          child: const Text('Fill in'),
        ),
      ],
    );
  }
}

/// Shown when editing an entry a recurring rule added.
class _FromRuleBanner extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
      decoration: BoxDecoration(
        color: AppColors.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(Icons.repeat_rounded, size: 18, color: AppColors.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Added by a recurring rule. Changes here affect only this one.',
              style: AppTextStyles.bodySm,
            ),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              GoRouter.of(context).push('/recurring');
            },
            child: const Text('Manage'),
          ),
        ],
      ),
    );
  }
}
