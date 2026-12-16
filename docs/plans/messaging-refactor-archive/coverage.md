# Line coverage, whole Flutter suite (session 2, 2026-12-15, master `20abf630`)

Command (throwaway worktree `../fireplace-msg-cov`, `frontend/`): `flutter.bat test --coverage` → `coverage/lcov.info`. Result line: `+4645 ~14: All tests passed!` (14 skipped locally: the crypto tests that need the native library), 3 min 05 s.

Line coverage counts a line as covered when ANY test executed it. It says nothing about whether a test would notice the line being wrong; the mutant sample (`mutants.md`) measures that.

| Group | Files in lcov | Lines hit / instrumented | % |
|---|---|---|---|
| connection provider | 8 | 671 / 757 | 88.6 |
| conversations_provider | 1 | 456 / 463 | 98.5 |
| messaging library | 27 | 3888 / 4308 | 90.3 |
| services/box | 32 | 2846 / 2943 | 96.7 |
| services/contacts | 10 | 1636 / 1730 | 94.6 |

Not in lcov at all (never loaded by a VM test): `services/box/box_friends.dart`, `box_outbox.dart`, `box_siblings.dart` (interfaces only), `box_media_store_web.dart`, `box_push_nids_web.dart`, `box_signer_web.dart` (web-only, 378 lines: no VM test can load them).

## Per file (messaging library, services/box, connection provider), lowest first

| File | % | Missed | Instrumented | Missed lines |
|---|---|---|---|---|
| `lib/providers/messaging/messaging_provider.first_contact_receive.dart` | 49.5 | 47 | 93 | 30, 34, 104, 107, 111, 115, 126, 129, 136, 146, 166-169, 171-174, 178-179, 181-183, 186-188, 193, 196, 198-199, 201, 208-209, 211-213, 215, 221-222, 224-225, 227-229, 234-236 |
| `lib/services/box/box_session_wiring.dart` | 62.3 | 20 | 53 | 8, 17, 28-31, 35, 44, 53, 62, 73, 79-80, 88-89, 97-98, 107, 114-115 |
| `lib/providers/connection/connection_provider.events.dart` | 63.0 | 34 | 92 | 82, 85, 88, 91, 94, 99, 104, 107, 110, 113, 116, 120, 123, 126, 130, 137, 140, 143, 146, 149, 152, 155, 172, 175, 179, 182-183, 186, 197, 208-212 |
| `lib/providers/messaging/messaging_provider.profile.dart` | 65.8 | 39 | 114 | 12, 71, 81, 90, 107-108, 122, 132-133, 151, 175-178, 183, 250, 257, 276, 286-287, 289, 292, 294-295, 298-299, 301, 303, 310-311, 313, 316, 318-320, 327-330 |
| `lib/providers/messaging/messaging_provider.send.dart` | 79.8 | 78 | 386 | 146, 172-173, 198, 247, 250, 317, 351-352, 390, 396, 400, 410-412, 415-416, 465-466, 477, 482, 486-489, 491-493, 497, 500, 510-512, 514-517, 519, 524, 681, 820, 822, 827-829, 833, 835, 838, 841, 1017-1019, 1033-1037, 1059-1060, 1063, 1066, 1068-1072, 1074-1078, 1080, 1082, 1085-1086, 1088, 1091-1092 |
| `lib/providers/messaging/messaging_provider.decrypt.dart` | 80.1 | 38 | 191 | 49, 54-56, 95-97, 99, 147, 149-151, 153-156, 160-161, 163-164, 166, 168, 178, 180, 182-183, 185, 187, 189-190, 309, 311, 319, 362, 401-402, 407-408 |
| `lib/providers/messaging/messaging_provider.box_sync.dart` | 82.8 | 35 | 204 | 29, 40, 71, 101, 134, 136, 150, 190-191, 204, 224-225, 227, 229, 271, 281, 288, 290-291, 308, 312, 362, 379, 387, 419, 437-440, 442, 447, 449-451, 454 |
| `lib/providers/messaging/messaging_provider.box_relay.dart` | 83.3 | 17 | 102 | 85, 126-127, 137, 154, 158, 160, 183, 185, 210, 215, 227, 238, 240, 243, 277-278 |
| `lib/providers/connection/connection_provider.reset_rebind.dart` | 85.7 | 12 | 84 | 62, 92, 155, 225, 238-241, 246-247, 251-252 |
| `lib/providers/messaging/messaging_provider.first_contact.dart` | 86.0 | 13 | 93 | 39, 79-80, 84-85, 101, 115, 117, 157-158, 163, 263, 265 |
| `lib/providers/messaging/messaging_provider.first_contact_relay.dart` | 87.0 | 6 | 46 | 18, 25, 30, 32, 34, 40 |
| `lib/providers/messaging/messaging_provider.box_sibling_read.dart` | 90.1 | 15 | 151 | 24-25, 28, 123, 132, 177, 186-187, 189, 192, 207, 229, 232, 404, 406 |
| `lib/providers/connection_provider.dart` | 90.8 | 27 | 294 | 164, 209-210, 227-228, 232, 470-471, 506, 512, 514-515, 562, 583, 598-599, 666, 672-674, 704, 719, 796-797, 877, 881-882 |
| `lib/providers/messaging/messaging_provider.box_resend.dart` | 91.0 | 11 | 122 | 178, 180-181, 186-188, 242-245, 249 |
| `lib/providers/messaging/messaging_provider.box_friend_read.dart` | 91.1 | 17 | 190 | 49, 180, 271-274, 278-285, 291, 342, 502 |
| `lib/providers/messaging/messaging_provider.box_pump.dart` | 92.6 | 18 | 243 | 107, 109, 125, 127, 226-228, 289, 383-384, 386, 429-432, 530-532 |
| `lib/providers/connection/connection_provider.contacts.dart` | 93.3 | 3 | 45 | 65-67 |
| `lib/providers/messaging/messaging_provider.first_contact_friend.dart` | 93.6 | 3 | 47 | 63, 93, 100 |
| `lib/providers/connection/connection_provider.box.dart` | 93.6 | 6 | 94 | 103, 109, 114-116, 148 |
| `lib/providers/messaging/messaging_provider.first_contact_accept.dart` | 93.6 | 7 | 110 | 73, 126, 181-183, 213, 286 |
| `lib/providers/messaging/messaging_provider.first_contact_end.dart` | 93.9 | 5 | 82 | 53, 166, 216, 231-232 |
| `lib/providers/messaging/messaging_provider.box_store.dart` | 94.0 | 9 | 149 | 127, 131, 189, 220-223, 345, 384 |
| `lib/services/box/box_sibling_rotation.dart` | 94.0 | 3 | 50 | 95-96, 124 |
| `lib/services/box/box_inbox.dart` | 94.5 | 8 | 145 | 59, 157-158, 345-346, 362-363, 383 |
| `lib/services/box/box_session_retire.dart` | 94.5 | 3 | 55 | 38, 105-106 |
| `lib/services/box/box_client.dart` | 94.9 | 20 | 389 | 72, 74, 89, 98-99, 103-104, 106-107, 109-110, 128, 133, 789, 847, 882, 916, 923, 941, 948 |
| `lib/providers/messaging/messaging_provider.box_media_send.dart` | 94.9 | 4 | 79 | 109, 193, 258, 260 |
| `lib/services/box/box_wire.dart` | 95.0 | 2 | 40 | 99, 229 |
| `lib/providers/messaging/messaging_provider.box_actions.dart` | 95.1 | 20 | 406 | 208, 212, 217, 318, 443, 534, 668, 713, 774-775, 779-780, 952-953, 963-964, 968-969, 1022-1023 |
| `lib/providers/connection/connection_provider.lifecycle.dart` | 95.3 | 4 | 85 | 33-34, 50-51 |
| `lib/services/box/box_media_store_io.dart` | 95.5 | 2 | 44 | 56-57 |
| `lib/services/box/box_signer.dart` | 95.7 | 1 | 23 | 21 |
| `lib/providers/messaging_provider.dart` | 95.8 | 14 | 331 | 349, 877, 980-983, 1006, 1010-1012, 1050, 1095, 1121, 1134 |
| `lib/services/box/box_session.dart` | 96.6 | 11 | 322 | 223, 430-431, 547, 549-550, 553, 779, 846, 875-876 |
| `lib/providers/messaging/messaging_provider.box_alive.dart` | 97.0 | 2 | 66 | 143, 145 |
| `lib/providers/messaging/messaging_provider.actions.dart` | 97.0 | 3 | 99 | 54, 100, 184 |
| `lib/services/box/box_session_connection.dart` | 97.1 | 4 | 138 | 112, 120-122 |
| `lib/providers/messaging/messaging_provider.box.dart` | 97.2 | 7 | 249 | 22, 255, 311, 330, 347, 547, 595 |
| `lib/services/box/box_notifiers.dart` | 97.2 | 5 | 180 | 210-211, 249, 263, 314 |
| `lib/providers/messaging/messaging_provider.box_send.dart` | 97.2 | 6 | 216 | 90, 196, 460-462, 565 |
| `lib/services/box/box_first_contact.dart` | 97.2 | 6 | 216 | 282, 520, 580, 624-625, 651 |
| `lib/services/box/box_catch_up.dart` | 98.0 | 3 | 148 | 210, 313, 364 |
| `lib/services/box/queue_seal.dart` | 98.0 | 1 | 50 | 77 |
| `lib/providers/messaging/messaging_provider.events.dart` | 98.4 | 1 | 62 | 87 |
| `lib/services/box/box_frame.dart` | 98.7 | 1 | 78 | 229 |
| `lib/providers/messaging/messaging_provider.history.dart` | 98.7 | 1 | 79 | 145 |
| `lib/services/box/box_friend_handoff.dart` | 98.9 | 4 | 350 | 680, 897-898, 900 |
| `lib/services/box/box_media_fetcher.dart` | 98.9 | 1 | 90 | 179 |
| `lib/services/box/box_sibling_swap.dart` | 98.9 | 1 | 92 | 278 |
| `lib/providers/messaging/messaging_provider.box_local_rows.dart` | 98.9 | 2 | 190 | 83, 232 |
| `lib/services/box/queue_keys.dart` | 99.0 | 1 | 103 | 135 |
| `lib/providers/messaging/messaging_provider.box_receipts.dart` | 99.0 | 2 | 208 | 340-341 |
| `lib/services/box/box_signer_stub.dart` | 100.0 | 0 | 1 |  |
| `lib/services/box/box_push_nids_stub.dart` | 100.0 | 0 | 2 |  |
| `lib/services/box/box_media_url.dart` | 100.0 | 0 | 7 |  |
| `lib/services/box/box_envelope.dart` | 100.0 | 0 | 11 |  |
| `lib/services/box/box_device_pause.dart` | 100.0 | 0 | 20 |  |
| `lib/services/box/box_media_store.dart` | 100.0 | 0 | 24 |  |
| `lib/services/box/box_push_nids.dart` | 100.0 | 0 | 24 |  |
| `lib/providers/connection/connection_provider.plaintext_sweep.dart` | 100.0 | 0 | 29 |  |
| `lib/providers/connection/connection_provider.resume.dart` | 100.0 | 0 | 34 |  |
| `lib/services/box/box_friend_gate.dart` | 100.0 | 0 | 36 |  |
| `lib/services/box/box_media_frame.dart` | 100.0 | 0 | 39 |  |
| `lib/services/box/box_device_list_refresh.dart` | 100.0 | 0 | 40 |  |
| `lib/services/box/box_sibling_alive.dart` | 100.0 | 0 | 46 |  |
| `lib/services/box/box_session_queues.dart` | 100.0 | 0 | 52 |  |
| `lib/services/box/box_session_deliver.dart` | 100.0 | 0 | 75 |  |
