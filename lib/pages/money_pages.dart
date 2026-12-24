/// Money pages: accounts with transfers ([AccountsPage], [AccountsCard])
/// and savings goals ([GoalsPage], [GoalsCard]). Each lives in its own
/// part file; the helpers below are shared by both.
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../providers/app_providers.dart';
import '../services/id_generator.dart';
import '../services/money_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_text_styles.dart';
import '../utils/format.dart';
import '../widgets/app_card.dart';
import '../widgets/app_sheet.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/empty_state.dart';
import '../widgets/glass_container.dart';
import '../widgets/label_value_row.dart';
import '../widgets/load_error.dart';

part 'money/accounts_page.dart';
part 'money/goals_page.dart';

Widget _constrained(Widget child) => Align(
  alignment: Alignment.topCenter,
  child: ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 720),
    child: child,
  ),
);

final _moneyFormatter = FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'));
final _signedMoneyFormatter = FilteringTextInputFormatter.allow(
  RegExp(r'[0-9.\-]'),
);

/// "₹1,200" or "−₹1,200".
String signedRupees(double v) =>
    v < 0 ? '−${formatRupees(v.abs())}' : formatRupees(v);
