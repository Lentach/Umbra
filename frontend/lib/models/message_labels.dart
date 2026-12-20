// The literal labels a message row's content carries when the app could not
// read it, and the rule that keeps a peer's text from passing for one.

const String kDecryptionFailedLabel = '[Decryption failed]';
const String kEncryptedPlaceholderLabel = '[encrypted]';
const String kRetiredMessageLabel = '[Message no longer stored on this device]';

/// Written when a send is attempted with no E2E stack ready. A sentinel like
/// the three above, so it gets a named constant like them — matching it by
/// hand is what let it reach a bubble raw (live QA 2026-08-31).
const String kEncryptionNotInitializedLabel = '[Encryption not initialized]';

/// A row the server marked `none_for_device` (spec §5.3 + §12 amendment
/// (viii)): it predates this device's link, so no envelope exists for it and
/// nothing can be decrypted. Distinct from `[Decryption failed]` on purpose —
/// nothing failed here.
const String kNotLinkedYetMessageLabel = '[Sent before this device was linked]';

/// A peer's text is data, but the app also marks rows it could not read with
/// the literal labels above, and every display and save rule keys on the exact
/// string. A friend who types one would get the fake "your keys are gone" row
/// and a message that is never saved (A3-UTL-03). Text equal to a label gets
/// one trailing zero-width space: invisible, and no longer a label. The
/// labels are never written to the wire, so no real row is touched.
String neutralizeSentinelText(String content) =>
    const {
      kDecryptionFailedLabel,
      kEncryptedPlaceholderLabel,
      kRetiredMessageLabel,
      kEncryptionNotInitializedLabel,
      kNotLinkedYetMessageLabel,
    }.contains(content)
    ? '$content\u200B'
    : content;
