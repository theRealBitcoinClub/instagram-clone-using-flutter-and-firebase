class SetName {
  const SetName(this.name);
  final String? name;

  factory SetName.fromJson(Map<String, dynamic> json) =>
      SetName(json['name'] as String?);

  static String get queryFields => 'name';
}

class SetProfile {
  const SetProfile(this.text);
  final String? text;

  factory SetProfile.fromJson(Map<String, dynamic> json) =>
      SetProfile(json['text'] as String?);

  static String get queryFields => 'text';
}

class SetPic {
  const SetPic(this.pic);
  final String? pic;

  factory SetPic.fromJson(Map<String, dynamic> json) =>
      SetPic(json['pic'] as String?);

  static String get queryFields => 'pic';
}
