import 'package:material_ui/material_ui.dart';

import '../services/app_mode_service.dart';
import '../services/sync_service.dart';
import 'confirm_dialog.dart';

/// Signing in as someone else clears the last account's data from this
/// device. Asks first when that would happen; true means go ahead.
Future<bool> confirmAccountSwitch(BuildContext context, String username) async {
  final modes = AppModeService();
  if (!await modes.wouldClearData(username)) return true;
  final previous = (await modes.account())!;
  final at = previous.lastIndexOf('@');
  final name = at > 0 ? previous.substring(0, at) : previous;
  final pending = await SyncService.pendingChanges();
  if (!context.mounted) return false;
  final lost = switch (pending) {
    0 => '',
    1 => " 1 change hasn't been uploaded and will be lost.",
    _ => " $pending changes haven't been uploaded and will be lost.",
  };
  return confirmDestructive(
    context,
    title: 'Switch to $username?',
    message: "$name's data will be removed from this device.$lost",
    action: 'Switch',
  );
}
