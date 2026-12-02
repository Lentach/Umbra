import 'package:flutter_test/flutter_test.dart';
import 'package:fireplace/models/profile_photo.dart';
import 'package:fireplace/models/user_model.dart';

void main() {
  group('UserModel', () {
    test('fromJson parses user', () {
      final json = {
        'id': 1,
        'username': 'testuser',
        'tag': '0427',
      };
      final user = UserModel.fromJson(json);
      expect(user.id, 1);
      expect(user.username, 'testuser');
      expect(user.tag, '0427');
      expect(user.displayHandle, 'testuser#0427');
    });

    test('fromJson parses full user', () {
      final json = {
        'id': 2,
        'username': 'testuser',
        'tag': '1234',
        'about': 'about me',
      };
      final user = UserModel.fromJson(json);
      expect(user.id, 2);
      expect(user.username, 'testuser');
      expect(user.tag, '1234');
      expect(user.about, 'about me');
    });

    test('copyWith preserves unchanged fields', () {
      final user = UserModel(id: 1, username: 'old', tag: '0001');
      final updated = user.copyWith(username: 'new');
      expect(updated.id, 1);
      expect(updated.username, 'new');
      expect(updated.tag, '0001');
    });

    test('copyWith clear flags null out fields and win over passed values', () {
      final user = UserModel(
        id: 1,
        username: 'old',
        tag: '0001',
        avatar: ProfilePhotoRef.cleared(5),
        about: 'hello world',
      );

      final avatarCleared = user.copyWith(clearAvatar: true);
      expect(avatarCleared.avatar, isNull);
      expect(avatarCleared.about, 'hello world');

      final aboutCleared = user.copyWith(clearAbout: true);
      expect(aboutCleared.about, isNull);
      expect(aboutCleared.avatar, isNotNull);

      // Clear flags must win even when a replacement value is also passed.
      final both = user.copyWith(
        avatar: ProfilePhotoRef.cleared(6),
        clearAvatar: true,
        about: 'new about',
        clearAbout: true,
      );
      expect(both.avatar, isNull);
      expect(both.about, isNull);
    });

    test('fromJson defaults tag to 0000 when absent', () {
      final user = UserModel.fromJson({
        'id': 3,
        'username': 'notag',
      });
      expect(user.tag, '0000');
      expect(user.displayHandle, 'notag#0000');
    });

    test(
      'fromJson reads about and ignores the photo keys an older server sent '
      '(decision 138)',
      () {
        final user = UserModel.fromJson({
          'id': 4,
          'username': 'photos',
          'tag': '9999',
          'about': 'bio text',
          'profilePictureUrl': '/media/avatars/a.jpg',
          'avatar': {'r': 1, 'x': 1},
          'profilePhotos': [
            {'id': 11, 'url': 'https://example.com/p1.png'},
          ],
        });
        expect(user.id, 4);
        expect(user.username, 'photos');
        expect(user.tag, '9999');
        expect(user.about, 'bio text');
        expect(user.avatar, isNull);
      },
    );
  });
}
