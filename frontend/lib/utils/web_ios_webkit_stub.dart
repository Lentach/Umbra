/// Non-web platforms never run Safari PWA composer fixes. A test sets this to
/// be the iPhone.
bool isIOSWebKitForTest = false;

bool isIOSWebKit() => isIOSWebKitForTest;
