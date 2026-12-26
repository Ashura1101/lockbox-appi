/// Entidad que representa una credencial guardada en la bóveda.
class Credential {
  final String id;
  final String sitioWeb;
  final String loginUser;
  final String password;
  final String? categoria;
  final String? notas;

  const Credential({
    required this.id,
    required this.sitioWeb,
    required this.loginUser,
    required this.password,
    this.categoria,
    this.notas,
  });

  factory Credential.fromJson(Map<String, dynamic> json) {
    return Credential(
      id: json['id'] as String? ?? '',
      sitioWeb: json['sitio_web'] as String? ?? '',
      loginUser: json['login_user'] as String? ?? '',
      password: json['password'] as String? ?? '',
      categoria: json['categoria'] as String?,
      notas: json['notas'] as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'sitio_web': sitioWeb,
      'login_user': loginUser,
      'password': password,
      'categoria': categoria,
      'notas': notas,
    };
  }

  Credential copyWith({
    String? id,
    String? sitioWeb,
    String? loginUser,
    String? password,
    String? categoria,
    String? notas,
  }) {
    return Credential(
      id: id ?? this.id,
      sitioWeb: sitioWeb ?? this.sitioWeb,
      loginUser: loginUser ?? this.loginUser,
      password: password ?? this.password,
      categoria: categoria ?? this.categoria,
      notas: notas ?? this.notas,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Credential &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          sitioWeb == other.sitioWeb &&
          loginUser == other.loginUser &&
          password == other.password &&
          categoria == other.categoria &&
          notas == other.notas;

  @override
  int get hashCode => Object.hash(id, sitioWeb, loginUser, password, categoria, notas);
}
