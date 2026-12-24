import 'package:flutter/foundation.dart';

import '../../utils/e2e_diag_log.dart';

/// One step of the messaging flow in the E2E diagnostic log (the hacker-mode
/// panel and `[E2E-FLOW]` debug lines): the step name and its fields, never
/// key material or message content.
void e2eFlowLog(String step, [Map<String, dynamic>? data]) {
  E2eDiagLog.add(step, data ?? {});
  if (kDebugMode) debugPrint('[E2E-FLOW] $step | ${data ?? {}}');
}

/// [e2eFlowLog] of a step in a friendship with [peer].
void friendFlowLog(String step, int peer, [Map<String, Object?>? more]) =>
    e2eFlowLog(step, {'peer': peer, ...?more});
