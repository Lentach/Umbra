"""Hand-made mutation sample (Phase 0, session 2). Throwaway worktree only.

Usage: python mutants.py <worktree> <out.json> <id> [<id> ...]
Each mutant: one exact text replacement that must match exactly once; the whole
Flutter suite runs; the file is restored with `git checkout`. Results append to
<out.json> after every mutant, so a killed run loses nothing.
"""
import json, re, subprocess, sys, time, os

MP = "frontend/lib/providers/messaging_provider.dart"
M = "frontend/lib/providers/messaging/messaging_provider."
S = "frontend/lib/services/box/"

MUTANTS = {
 "M01": (M + "send.dart", "duplicate-send latch never blocks (SEND_DUPLICATE_BLOCKED)",
  "    if (!_emittedSendTempIds.add(tempId)) {\n      _e2eFlowLog('SEND_DUPLICATE_BLOCKED', {",
  "    if (!_emittedSendTempIds.add(tempId) && false) {\n      _e2eFlowLog('SEND_DUPLICATE_BLOCKED', {"),
 "M02": (M + "send.dart", "_markMessageFailed no longer releases the send latch",
  "    // Failed = eligible for retry; release the exactly-once send latch.\n    _emittedSendTempIds.remove(tempId);\n",
  "    // Failed = eligible for retry; release the exactly-once send latch.\n"),
 "M03": (M + "box_send.dart", "box send does not enter _boxInFlight",
  "    _boxInFlight.add(tempId);\n    try {\n      if (_peersAllPaused(route, recipientId, tempId)) return false;",
  "    try {\n      if (_peersAllPaused(route, recipientId, tempId)) return false;"),
 "M04": (M + "box_store.dart", "_storeBoxMessage: first stale-epoch exit removed",
  "    if (_boxReadStale) return false;\n    final enc = _encryptionProvider!..cacheDecryption(msg.id, msg);",
  "    final enc = _encryptionProvider!..cacheDecryption(msg.id, msg);"),
 "M05": (M + "box_store.dart", "_storeBoxMessage: second stale-epoch exit removed",
  "    // nowhere, and not finished, so the old account's next offer re-reads it.\n    if (_boxReadStale) return false;\n",
  "    // nowhere, and not finished, so the old account's next offer re-reads it.\n"),
 "M06": (M + "box_pump.dart", "_friendQueueBusy always false (a send may overtake a waiting row)",
  "    if (_pumping.contains((own, friend))) return true;\n",
  "    return false;\n"),
 "M07": (M + "box.dart", "recordExists early return removed (a stored frame is read again)",
  "    if (await enc.recordExists(msg.id) == true) return true;\n",
  ""),
 "M08": (MP, "clearAll no longer deletes the kept unsent copies (decision 104)",
  "      _encryptionProvider?.clearBoxUnsent(signedOut).ignore();\n",
  ""),
 "M09": (MP, "onConnect(reconnect) keeps _emittedSendTempIds",
  "      _pendingEdits.clear();\n      _emittedSendTempIds.clear();\n      _identityRefusedSendTempIds.clear();\n      // A box send's retry must reuse its wire id",
  "      _pendingEdits.clear();\n      _identityRefusedSendTempIds.clear();\n      // A box send's retry must reuse its wire id"),
 "M10": (MP, "onConnect(reconnect) drops every send token (a retry gets a new wire id)",
  "      _sendTokenByTempId.removeWhere(\n        (tempId, _) => !_boxTempIds.contains(tempId),\n      );",
  "      _sendTokenByTempId.clear();"),
 "M11": (MP, "clearAll does not bump _boxSessionEpoch",
  "\n    _boxUnsaved.clear();\n    _boxSessionEpoch++;\n",
  "\n    _boxUnsaved.clear();\n"),
 "M12": (MP, "onConnect(fresh) does not bump _boxSessionEpoch",
  "\n      _boxUnsaved.clear();\n      _boxSessionEpoch++;\n",
  "\n      _boxUnsaved.clear();\n"),
 "M13": (S + "box_inbox.dart", "read queued BEFORE the ack (order swap)",
  "    await _ack(entry, auth, delivery.id);\n    // A read row (a redelivery) is skipped by `_read`, which reads only what\n    // the journal still lists as pending.\n    _queueRead(entry);",
  "    _queueRead(entry);\n    await _ack(entry, auth, delivery.id);"),
 "M14": (S + "box_session_queues.dart", "_onLost ignores a refused self-queue",
  "    if (rid == _self?.rid) _self = null;\n",
  ""),
 "M15": (MP, "clearAll keeps _decryptChainBySender",
  "    _decryptChainBySender.clear();\n",
  ""),
 "M16": (M + "box_send.dart", "sent message: the proof read is skipped (kept copy dropped unproven)",
  "      if (await enc.recordExists(localId) == true) {\n        // A peer device took it and our copy is stored",
  "      if (true || await enc.recordExists(localId) == true) {\n        // A peer device took it and our copy is stored"),
 "M17": (MP, "clearAll does not clear the pump state",
  "\n    _clearPumpState();\n    _sendTokenByTempId.clear();",
  "\n    _sendTokenByTempId.clear();"),
 "M18": (S + "box_inbox.dart", "delivery is never acked",
  "    await _ack(entry, auth, delivery.id);\n    // A read row (a redelivery) is skipped by `_read`, which reads only what",
  "    // A read row (a redelivery) is skipped by `_read`, which reads only what"),
}


def run(wt, out, ids):
    results = json.load(open(out)) if os.path.exists(out) else {}
    for mid in ids:
        path, what, old, new = MUTANTS[mid]
        full = os.path.join(wt, path)
        src = open(full, encoding="utf-8", newline="").read()
        nl = "\r\n" if "\r\n" in src else "\n"
        o, n = old.replace("\n", nl), new.replace("\n", nl)
        count = src.count(o)
        if count != 1:
            results[mid] = {"what": what, "file": path, "status": "NOT APPLIED", "matches": count}
            json.dump(results, open(out, "w"), indent=1)
            continue
        line = src[: src.index(o)].count("\n") + 1
        open(full, "w", encoding="utf-8", newline="").write(src.replace(o, n))
        t0 = time.time()
        p = subprocess.run("flutter.bat test --reporter expanded", cwd=os.path.join(wt, "frontend"),
                           shell=True, capture_output=True, text=True, encoding="utf-8", errors="replace")
        subprocess.run(["git", "-C", wt, "checkout", "--", path], check=True)
        text = p.stdout + p.stderr
        failed = sorted(set(re.findall(r"^\d+:\d+ \+\d+(?: ~\d+)? -\d+: (.+?) \[E\]\s*$", text, re.M)))
        tail = [l for l in text.strip().splitlines() if l.strip()][-1][:200]
        compile_err = "Compilation failed" in text or "Error: " in text and "loading " in text and not failed
        results[mid] = {"what": what, "file": path, "line": line, "exit": p.returncode,
                        "status": "KILLED" if p.returncode != 0 else "SURVIVED",
                        "failed_count": len(failed), "failed": failed[:12], "tail": tail,
                        "compile_error_suspected": bool(compile_err), "seconds": round(time.time() - t0)}
        json.dump(results, open(out, "w"), indent=1)
        print(mid, results[mid]["status"], len(failed), tail, flush=True)


if __name__ == "__main__":
    run(sys.argv[1], sys.argv[2], sys.argv[3:])
