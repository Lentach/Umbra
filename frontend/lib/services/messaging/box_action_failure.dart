/// A box message action NO device took (metadata-privacy item 4, E19a,
/// E19l): its optimistic state is already undone, and the chat screen says
/// so. An edit whose time is over ([editTooLate]) is not worth another try. A
/// reaction reports through its own `Future<bool>`.
enum BoxActionFailure { pin, edit, editTooLate, delete }
