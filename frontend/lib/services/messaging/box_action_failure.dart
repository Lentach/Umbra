/// What the chat screen says about a box message action of ours
/// (metadata-privacy item 4, E19a, E19l). [pin], [edit], [delete]: it did not
/// go and its optimistic state is undone already; an edit whose time is over
/// ([editTooLate]) is not worth another try; a reaction that did not go reports
/// through its own `Future<bool>`. [waits] is no failure: a pin, an edit or a
/// reaction stands, no device of the friend has taken it yet, and it goes out
/// by itself (decision 170); [waitsWhileThere] is the same for an edit or a
/// reaction whose message disappears by its timer: it goes only before that.
enum BoxActionFailure { pin, edit, editTooLate, delete, waits, waitsWhileThere }
