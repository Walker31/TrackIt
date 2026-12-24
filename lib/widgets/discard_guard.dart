import 'package:material_ui/material_ui.dart';

import 'app_sheet.dart';
import 'confirm_dialog.dart';

/// Wraps an entry sheet so that closing it while [dirty] (Back, Escape, a
/// tap outside, a swipe down, or a close button using `maybePop`) asks
/// before throwing away what was entered. `Navigator.pop` skips the
/// question, so use that after saving.
class DiscardGuard extends StatefulWidget {
  /// Whether closing now would lose something the user entered.
  final bool dirty;

  /// Changing something that exists, rather than adding a new entry.
  final bool editing;
  final Widget child;

  const DiscardGuard({
    super.key,
    required this.dirty,
    this.editing = false,
    required this.child,
  });

  @override
  State<DiscardGuard> createState() => _DiscardGuardState();
}

class _DiscardGuardState extends State<DiscardGuard> {
  /// Down-drag on the sheet so far.
  double _dragDown = 0;

  Future<void> _ask() async {
    final discard = await confirmDestructive(
      context,
      title: widget.editing ? 'Discard your changes?' : 'Discard this entry?',
      message: widget.editing
          ? 'What you changed will not be saved.'
          : 'What you entered will not be saved.',
      action: 'Discard',
      cancel: 'Keep editing',
    );
    if (discard && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    // A bottom sheet dragged down closes without asking, so while there is
    // something to lose, the drag is caught here and turned into the
    // discard question. Scrolling inside the form is unaffected. The
    // detector is always in the tree (with no handlers when clean) so the
    // form below keeps its state when the first keystroke makes it dirty.
    final catchDrag = widget.dirty && !SheetPresentation.isDialog(context);
    return PopScope(
      canPop: !widget.dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _ask();
      },
      child: GestureDetector(
        onVerticalDragStart: catchDrag ? (_) => _dragDown = 0 : null,
        onVerticalDragUpdate: catchDrag ? (d) => _dragDown += d.delta.dy : null,
        onVerticalDragEnd: catchDrag
            ? (d) {
                if (_dragDown > 60 || (d.primaryVelocity ?? 0) > 700) {
                  Navigator.maybePop(context);
                }
              }
            : null,
        child: widget.child,
      ),
    );
  }
}
