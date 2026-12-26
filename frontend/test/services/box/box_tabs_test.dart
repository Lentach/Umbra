import 'package:fireplace/services/box/box_tabs.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/passcode_fakes.dart';

void main() {
  late FakeLockSignalHub browser;
  setUp(() => browser = FakeLockSignalHub());

  test('a page goes away: the tab in front asks for the queues, once', () {
    final front = _Tab(browser);
    final other = _Tab(browser)..inFront = false;

    other.tabs.leave();
    expect([front.asked, other.asked], [1, 0]);

    front.tabs.takeOwed();
    expect(front.asked, 1);
  });

  test('a hidden or a locked tab leaves the queues alone; it asks once it is '
      'in front and open, however many pages have left', () {
    final hidden = _Tab(browser)..inFront = false;
    final locked = _Tab(browser)..locked = true;
    _Tab(browser)
      ..tabs.leave()
      ..tabs.leave();
    expect([hidden.asked, locked.asked], [0, 0]);

    hidden
      ..inFront = true
      ..tabs.takeOwed()
      ..tabs.takeOwed();
    locked
      ..locked = false
      ..tabs.takeOwed();

    expect([hidden.asked, locked.asked], [1, 1]);
  });

  test('nobody has left: coming to the front asks for nothing', () {
    final tab = _Tab(browser)..tabs.takeOwed();
    expect(tab.asked, 0);
  });
}

class _Tab {
  _Tab(FakeLockSignalHub browser) {
    tabs = BoxTabs(
      mayTake: () => inFront && !locked,
      take: () => asked++,
      open: browser.open,
    );
  }

  late final BoxTabs tabs;
  bool inFront = true;
  bool locked = false;
  int asked = 0;
}
