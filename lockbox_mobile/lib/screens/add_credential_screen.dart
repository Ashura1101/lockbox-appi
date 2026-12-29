import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../controllers/auth_controller.dart';
import '../core/error_messages.dart';
import '../models/credential.dart';
import '../services/api_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_tokens.dart';
import '../widgets/lockbox_section_card.dart';
import '../widgets/password_strength.dart';
import '../widgets/service_avatar.dart';
import 'password_generator_dialog.dart';

/// Formulario para crear o editar una credencial cifrada E2EE.
class AddCredentialScreen extends StatefulWidget {
  final Credential? credential;

  const AddCredentialScreen({super.key, this.credential});

  bool get isEditing => credential != null;

  @override
  State<AddCredentialScreen> createState() => _AddCredentialScreenState();
}

class _AddCredentialScreenState extends State<AddCredentialScreen> {
  final _siteController = TextEditingController();
  final _userController = TextEditingController();
  final _passwordController = TextEditingController();
  final _notesController = TextEditingController();
  late String _categoria;
  bool _isLoading = false;
  bool _obscure = true;
  bool _didConfirmDuplicate = false;
  String? _error;

  bool get _isEditing => widget.credential != null;

  @override
  void initState() {
    super.initState();
    final cred = widget.credential;
    final existingCat = cred?.categoria?.trim();
    if (existingCat != null && existingCat.isNotEmpty) {
      final all = context.read<AuthController>().allCategories;
      _categoria = all.firstWhere(
        (c) => c.toLowerCase() == existingCat.toLowerCase(),
        orElse: () => existingCat,
      );
    } else {
      _categoria = 'Otros';
    }
    if (cred != null) {
      _siteController.text = cred.sitioWeb;
      _userController.text = cred.loginUser;
      _passwordController.text = cred.password;
      _notesController.text = cred.notas ?? '';
    }
  }

  @override
  void dispose() {
    _siteController.dispose();
    _userController.dispose();
    _passwordController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  /// Abre el generador avanzado y, si el usuario acepta, inyecta la clave.
  Future<void> _openGenerator() async {
    final password = await showPasswordGeneratorDialog(context);
    if (password == null || !mounted) return;
    setState(() {
      _passwordController.text = password;
      _obscure = false;
    });
  }

  /// Acceso rápido para crear una nueva categoría personalizada cifrada con VEK.
  Future<void> _createQuickCategory() async {
    final created = await showDialog<String>(
      context: context,
      builder: (_) => const _QuickCreateCategoryDialog(),
    );

    if (created == null || !mounted) return;
    try {
      final savedName = await context.read<AuthController>().addCustomCategory(
            created,
          );
      if (!mounted) return;
      setState(() => _categoria = savedName);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(mensajeDeError(e, accion: 'crear la categoría'))),
      );
    }
  }

  Future<void> _submit() async {
    final auth = context.read<AuthController>();
    final site = _siteController.text.trim();
    final user = _userController.text.trim();
    final password = _passwordController.text;
    final notas = _notesController.text.trim();

    setState(() => _error = null);

    if (site.isEmpty || user.isEmpty) {
      setState(() => _error = 'Completa todos los campos.');
      return;
    }

    if (!_isEditing && password.isEmpty) {
      setState(() => _error = 'Completa todos los campos.');
      return;
    }

    final String? passwordCambiada = _isEditing
        ? (password != widget.credential!.password ? password : null)
        : password;

    Future<void> guardar({bool confirmDuplicate = false}) async {
      if (_isEditing) {
        await auth.updateCredential(
          id: widget.credential!.id,
          sitioWeb: site,
          loginUser: user,
          password: passwordCambiada,
          categoria: _categoria,
          notas: notas,
          confirmDuplicate: confirmDuplicate,
        );
      } else {
        await auth.addCredential(
          sitioWeb: site,
          loginUser: user,
          password: password,
          categoria: _categoria,
          notas: notas,
          confirmDuplicate: confirmDuplicate,
        );
      }
    }

    setState(() => _isLoading = true);
    try {
      await guardar();
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (e is DuplicatePasswordException && !_didConfirmDuplicate) {
        if (!mounted) return;
        final confirmar = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Contraseña repetida'),
            content: Text('${e.message} ¿Guardar de todas formas?'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancelar'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Guardar igual'),
              ),
            ],
          ),
        );
        _didConfirmDuplicate = confirmar == true;
        if (confirmar == true && mounted) {
          try {
            await guardar(confirmDuplicate: true);
            if (mounted) Navigator.of(context).pop();
          } catch (e2) {
            if (!mounted) return;
            setState(
              () => _error = mensajeDeError(
                e2,
                accion: _isEditing
                    ? 'guardar los cambios'
                    : 'guardar la credencial',
              ),
            );
          }
        }
        return;
      }
      if (!mounted) return;
      setState(
        () => _error = mensajeDeError(
          e,
          accion: _isEditing ? 'guardar los cambios' : 'guardar la credencial',
        ),
      );
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final allCategories = context.select<AuthController, List<String>>(
      (a) => a.allCategories,
    );
    final categories = <String>[];
    final seenExact = <String>{};
    for (final raw in allCategories) {
      final clean = raw.trim();
      if (clean.isEmpty) continue;
      if (seenExact.add(clean)) {
        categories.add(clean);
      }
    }
    final normalizedSelected =
        _categoria.trim().isEmpty ? 'Otros' : _categoria.trim();
    final matchedIndex = categories.indexWhere(
      (c) => c.toLowerCase() == normalizedSelected.toLowerCase(),
    );
    final String selectedCategoria;
    if (matchedIndex >= 0) {
      selectedCategoria = categories[matchedIndex];
    } else {
      selectedCategoria = normalizedSelected;
      if (seenExact.add(selectedCategoria)) {
        categories.add(selectedCategoria);
      }
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(_isEditing ? 'Editar Credencial' : 'Nueva credencial'),
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: AppSizes.maxFormWidth),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _siteController,
                    builder: (context, siteValue, _) => ServiceAvatar(
                      sitioWeb: siteValue.text,
                      categoria: selectedCategoria,
                      size: AppSizes.avatarLg + 6,
                      animate: true,
                      heroTag: _isEditing
                          ? 'service_avatar_${widget.credential!.id}'
                          : null,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  LockboxSectionCard(
                    title: 'Servicio y categoría',
                    child: Column(
                      children: [
                        TextField(
                          controller: _siteController,
                          textInputAction: TextInputAction.next,
                          decoration: const InputDecoration(
                            labelText: 'Sitio web / aplicación',
                            hintText: 'ej. github.com',
                            prefixIcon: Icon(Icons.language_rounded),
                          ),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: DropdownButtonFormField<String>(
                                key: ValueKey(
                                  'category_dropdown_$selectedCategoria',
                                ),
                                isExpanded: true,
                                initialValue: selectedCategoria,
                                decoration: const InputDecoration(
                                  labelText: 'Categoría',
                                  prefixIcon: Icon(Icons.folder_outlined),
                                ),
                                items: categories
                                    .map(
                                      (cat) => DropdownMenuItem(
                                        value: cat,
                                        child: Text(
                                          cat,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    )
                                    .toList(),
                                onChanged: (value) {
                                  if (value != null) {
                                    setState(() => _categoria = value);
                                  }
                                },
                              ),
                            ),
                            const SizedBox(width: AppSpacing.xs),
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: IconButton.outlined(
                                tooltip: 'Nueva categoría',
                                style: IconButton.styleFrom(
                                  side: BorderSide(color: colors.borderSubtle),
                                  shape: const RoundedRectangleBorder(
                                    borderRadius: AppRadius.mdAll,
                                  ),
                                  minimumSize: const Size(
                                    AppSizes.minTouchTarget,
                                    AppSizes.minTouchTarget,
                                  ),
                                ),
                                icon: Icon(
                                  Icons.add_rounded,
                                  color: colors.brandPrimary,
                                ),
                                onPressed:
                                    _isLoading ? null : _createQuickCategory,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  LockboxSectionCard(
                    title: 'Credenciales de acceso',
                    child: Column(
                      children: [
                        TextField(
                          controller: _userController,
                          textInputAction: TextInputAction.next,
                          autocorrect: false,
                          decoration: const InputDecoration(
                            labelText: 'Usuario / correo',
                            prefixIcon: Icon(Icons.person_outline_rounded),
                          ),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        TextField(
                          controller: _passwordController,
                          obscureText: _obscure,
                          style: context.monoTextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                          ),
                          decoration: InputDecoration(
                            labelText: 'Contraseña',
                            prefixIcon: const Icon(Icons.key_rounded),
                            suffixIcon: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: 'Generar contraseña segura',
                                  visualDensity: VisualDensity.compact,
                                  constraints: const BoxConstraints(
                                    minWidth: 40,
                                    minHeight: 40,
                                  ),
                                  icon: Icon(
                                    Icons.auto_awesome_rounded,
                                    color: colors.brandPrimary,
                                  ),
                                  onPressed: _openGenerator,
                                ),
                                IconButton(
                                  tooltip: _obscure
                                      ? 'Mostrar contraseña'
                                      : 'Ocultar contraseña',
                                  visualDensity: VisualDensity.compact,
                                  constraints: const BoxConstraints(
                                    minWidth: 40,
                                    minHeight: 40,
                                  ),
                                  icon: Icon(
                                    _obscure
                                        ? Icons.visibility_outlined
                                        : Icons.visibility_off_outlined,
                                  ),
                                  onPressed: () =>
                                      setState(() => _obscure = !_obscure),
                                ),
                              ],
                            ),
                          ),
                        ),
                        ValueListenableBuilder<TextEditingValue>(
                          valueListenable: _passwordController,
                          builder: (context, passValue, _) =>
                              PasswordStrengthIndicator(
                            password: passValue.text,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  LockboxSectionCard(
                    title: 'Notas cifradas',
                    child: TextField(
                      controller: _notesController,
                      minLines: 2,
                      maxLines: 5,
                      keyboardType: TextInputType.multiline,
                      decoration: const InputDecoration(
                        labelText: 'Notas (opcional)',
                        hintText: 'Detalles adicionales cifrados con AES-256-GCM',
                        alignLabelWithHint: true,
                      ),
                    ),
                  ),
                  AnimatedSize(
                    duration: AppMotion.fast,
                    child: _error != null
                        ? Padding(
                            padding: const EdgeInsets.only(top: AppSpacing.md),
                            child: LockboxAlertBanner(message: _error!),
                          )
                        : const SizedBox.shrink(),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: _isLoading ? null : _submit,
                      child: _isLoading
                          ? SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                                color: colors.onBrandPrimary,
                              ),
                            )
                          : Text(
                              _isEditing
                                  ? 'Guardar Cambios'
                                  : 'Guardar credencial',
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Diálogo con ciclo de vida propio para evitar `TextEditingController`
/// liberado antes de finalizar la animación de cierre de la ruta modal.
class _QuickCreateCategoryDialog extends StatefulWidget {
  const _QuickCreateCategoryDialog();

  @override
  State<_QuickCreateCategoryDialog> createState() =>
      _QuickCreateCategoryDialogState();
}

class _QuickCreateCategoryDialogState
    extends State<_QuickCreateCategoryDialog> {
  final _controller = TextEditingController();
  String? _dialogError;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _confirm() {
    final name = _controller.text.trim();
    if (name.isEmpty) {
      setState(() => _dialogError = 'Ingresa un nombre válido.');
      return;
    }
    Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: const Text('Nueva categoría'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textCapitalization: TextCapitalization.sentences,
        onSubmitted: (_) => _confirm(),
        decoration: InputDecoration(
          labelText: 'Nombre de la categoría',
          hintText: 'ej. Finanzas, Servidores, Salud',
          errorText: _dialogError,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _confirm,
          child: const Text('Crear'),
        ),
      ],
    );
  }
}
