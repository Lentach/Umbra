---
description: Use when touching the passcode lock — passcode screens, auto-lock timer, wake curtain (#fp-curtain), web key wrapping (KEK, fpwk1 envelopes), the erase panel, or lock-state routing.
condition: ".*"
scope: "tool:edit(frontend/lib/**/passcode*), tool:write(frontend/lib/**/passcode*), tool:edit(frontend/lib/services/lock_clock*), tool:write(frontend/lib/services/lock_clock*), tool:edit(frontend/lib/utils/privacy_curtain*), tool:write(frontend/lib/utils/privacy_curtain*), tool:edit(frontend/lib/services/e2e_lock_revoker.dart), tool:write(frontend/lib/services/e2e_lock_revoker.dart), tool:edit(frontend/lib/services/encryption/content_key_wrap.dart), tool:write(frontend/lib/services/encryption/content_key_wrap.dart), tool:edit(frontend/web/index.html), tool:write(frontend/web/index.html)"
---

# Passcode lock

Read **`frontend/docs/passcode-lock.md`** before the first edit (verbatim former `frontend/CLAUDE.md` §10, released 0.2.22). The attach picker is exempt from the lock (a 0 s auto-lock loses the pick); never serve a web build below `d446a9d` to a browser with the passcode ON.
