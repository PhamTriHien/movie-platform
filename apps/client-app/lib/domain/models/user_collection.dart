class UserCollection {
  const UserCollection({
    required this.id,
    required this.name,
    required this.titleSlugs,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final List<String> titleSlugs;
  final DateTime createdAt;
  final DateTime updatedAt;

  UserCollection copyWith({
    String? name,
    List<String>? titleSlugs,
    DateTime? updatedAt,
  }) {
    return UserCollection(
      id: id,
      name: name ?? this.name,
      titleSlugs: titleSlugs ?? this.titleSlugs,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'titleSlugs': titleSlugs,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
      };

  factory UserCollection.fromJson(Map<String, dynamic> json) {
    final epochZero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final rawSlugs = json['titleSlugs'] ?? json['title_slugs'];
    final slugs = rawSlugs is List
        ? rawSlugs
            .map((item) => item.toString().trim())
            .where((slug) => slug.isNotEmpty)
            .toList(growable: false)
        : const <String>[];
    final created = DateTime.tryParse(
          (json['createdAt'] ?? json['created_at'])?.toString() ?? '',
        )?.toUtc() ??
        epochZero;
    final updated = DateTime.tryParse(
          (json['updatedAt'] ?? json['updated_at'])?.toString() ?? '',
        )?.toUtc() ??
        created;

    return UserCollection(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      titleSlugs: slugs,
      createdAt: created,
      updatedAt: updated,
    );
  }
}
