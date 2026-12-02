import 'profile_photo.dart';

class UserModel {
  final int id;
  final String username;
  final String tag;

  /// The end-to-end photo reference (decision 138) — the photo this account
  /// itself sent, never the server's word. It decides what shows: the
  /// decrypted file, else initials (a removed photo, a cleared reference,
  /// included).
  final ProfilePhotoRef? avatar;
  final String? about;

  UserModel({
    required this.id,
    required this.username,
    required this.tag,
    this.avatar,
    this.about,
  });

  String get displayHandle => '$username#$tag';

  factory UserModel.fromJson(Map<String, dynamic> json) {
    return UserModel(
      id: json['id'] as int,
      username: json['username'] as String,
      tag: json['tag'] as String? ?? '0000',
      about: json['about'] as String?,
    );
  }

  UserModel copyWith({
    int? id,
    String? username,
    String? tag,
    ProfilePhotoRef? avatar,
    bool clearAvatar = false,
    String? about,
    bool clearAbout = false,
  }) {
    return UserModel(
      id: id ?? this.id,
      username: username ?? this.username,
      tag: tag ?? this.tag,
      avatar: clearAvatar ? null : avatar ?? this.avatar,
      about: clearAbout ? null : about ?? this.about,
    );
  }
}
