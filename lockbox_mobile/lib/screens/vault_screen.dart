import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../controllers/auth_controller.dart';
import '../core/error_messages.dart';
import '../models/credential.dart';
import '../services/backup_file_platform_service.dart';
import '../services/encrypted_backup_service.dart';
import '../services/secure_clipboard_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_tokens.dart';
import '../theme/theme_controller.dart';
import '../widgets/animated_copy_button.dart';
import '../widgets/lockbox_section_card.dart';
import '../widgets/service_avatar.dart';
import '../widgets/vault_empty_state.dart';
import 'add_credential_screen.dart';
import 'credential_detail_screen.dart';

/// Pantalla principal que muestra la bóveda de credenciales E2EE
/// con diseño "Nordic Air" (Material 3, adaptativo, oscuro + claro).
class VaultScreen extends StatefulWidget {
  final BackupFilePlatformService backupFileService;

  const VaultScreen({
    super.key,
    this.backupFileService = const BackupFilePlatformService(),
  });

  @override
  State<VaultScreen> createState() => _VaultScreenState();
}

class _VaultScreenState extends State<VaultScreen> {
  final _clipboard = SecureClipboardService();
  final _searchController = TextEditingController();
  String _query = '';
  String _categoriaSeleccionada = 'Todas';
  bool _biometricHardwareAvailable = false;
  final Set<String> _eliminando = <String>{};

  List<Credential>? _cachedSource;
  String _cachedQuery = '';
  String _cachedCategory = 'Todas';
  List<Credential> _cachedFiltered = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final auth = context.read<AuthController>();
      auth.loadCredentials();
      final hw = await auth.isBiometricAvailable();
      if (mounted) {
        setState(() => _biometricHardwareAvailable = hw);
      }
    });
  }

  @override
  void dispose() {
    _clipboard.dispose();
    _searchController.dispose();
    super.dispose();
  }

  List<Credential> _filtrar(List<Credential> credenciales) {
    if (identical(_cachedSource, credenciales) &&
        _cachedQuery == _query &&
        _cachedCategory == _categoriaSeleccionada) {
      return _cachedFiltered;
    }
    final q = _query.trim().toLowerCase();
    final catFilter = _categoriaSeleccionada.trim().toLowerCase();
    final filtered = credenciales.where((cred) {
      final coincideCategoria = _categoriaSeleccionada == 'Todas' ||
          (cred.categoria ?? '').trim().toLowerCase() == catFilter;
      final coincideTexto = q.isEmpty ||
          cred.sitioWeb.toLowerCase().contains(q) ||
          cred.loginUser.toLowerCase().contains(q) ||
          (cred.notas ?? '').toLowerCase().contains(q);
      return coincideCategoria && coincideTexto;
    }).toList();
    _cachedSource = credenciales;
    _cachedQuery = _query;
    _cachedCategory = _categoriaSeleccionada;
    _cachedFiltered = filtered;
    return filtered;
  }

  Future<void> _copiarPassword(Credential cred) async {
    await _clipboard.copyWithAutoClear(
      cred.password,
      onCleared: () {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Portapapeles limpiado por seguridad')),
        );
      },
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Copiado. Se limpiará en 30 segundos.')),
    );
  }

  Future<void> _eliminarCredencial(Credential cred) async {
    final colors = context.lockboxColors;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Eliminar credencial'),
        content: Text(
          '¿Seguro que deseas eliminar la credencial de "${cred.sitioWeb}"?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: colors.danger,
              foregroundColor: colors.onDanger,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );

    if (confirm != true || !mounted) return;
    if (_eliminando.contains(cred.id)) return;
    setState(() => _eliminando.add(cred.id));
    final auth = context.read<AuthController>();
    try {
      await auth.deleteCredential(cred.id);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(mensajeDeError(e, accion: 'eliminar la credencial')),
        ),
      );
    } finally {
      if (mounted) setState(() => _eliminando.remove(cred.id));
    }
  }

  Future<void> _toggleBiometricUnlock() async {
    final auth = context.read<AuthController>();
    final target = !auth.isBiometricEnabled;
    final ok = await auth.setBiometricUnlockEnabled(target);
    if (!mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            auth.lastBiometricError ??
                'No se pudo actualizar el desbloqueo biométrico.',
          ),
        ),
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          target
              ? 'Desbloqueo biométrico activado (clave protegida en Android Keystore).'
              : 'Desbloqueo biométrico desactivado.',
        ),
      ),
    );
  }

  Future<void> _syncWithPc() async {
    final auth = context.read<AuthController>();
    var outcome = await auth.syncWithPc();
    if (!mounted) return;

    if (outcome.status == SyncOutcomeStatus.requiresPairingPassword) {
      final pwd = await showDialog<String>(
        context: context,
        builder: (_) => const _PcPairingPasswordDialog(),
      );
      if (pwd == null || pwd.isEmpty || !mounted) return;
      outcome = await auth.syncWithPc(masterPassword: pwd);
      if (!mounted) return;
    }

    final messenger = ScaffoldMessenger.of(context);
    switch (outcome.status) {
      case SyncOutcomeStatus.synced:
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Bóveda sincronizada con tu PC.'),
          ),
        );
        break;
      case SyncOutcomeStatus.offline:
        messenger.showSnackBar(
          const SnackBar(
            content: Text(
              'PC no detectada en el puente local. Tus contraseñas siguen guardadas y protegidas en este teléfono.',
            ),
          ),
        );
        break;
      case SyncOutcomeStatus.conflict:
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              outcome.message ?? 'Se detectó un conflicto de sincronización.',
            ),
          ),
        );
        break;
      case SyncOutcomeStatus.error:
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              outcome.message ?? 'No se pudo completar la vinculación con el PC.',
            ),
          ),
        );
        break;
      case SyncOutcomeStatus.requiresPairingPassword:
        break;
    }
  }

  Future<void> _openPcBridgeConfigDialog() async {
    await showDialog<void>(
      context: context,
      builder: (_) => const _PcBridgeConfigDialog(),
    );
  }

  Future<void> _openManageCategoriesDialog() async {
    await showDialog<void>(
      context: context,
      builder: (context) => const _ManageCategoriesDialog(),
    );
  }

  String _suggestedBackupFileName() {
    final now = DateTime.now();
    String p2(int n) => n.toString().padLeft(2, '0');
    return 'lockbox_respaldo_${now.year}${p2(now.month)}${p2(now.day)}_${p2(now.hour)}${p2(now.minute)}.lockbox';
  }

  Future<void> _exportEncryptedBackup() async {
    final password = await showDialog<String>(
      context: context,
      builder: (_) => const _ExportBackupPasswordDialog(),
    );
    if (password == null || !mounted) return;

    final auth = context.read<AuthController>();
    final messenger = ScaffoldMessenger.of(context);
    try {
      final content = await auth.createEncryptedBackupContent(password);
      if (!mounted) return;
      final saved = await auth.runWithExternalPickerGuard(
        () => widget.backupFileService.saveBackupFile(
          fileName: _suggestedBackupFileName(),
          content: content,
        ),
      );
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            saved
                ? 'Respaldo cifrado (.lockbox) guardado. Ya puedes conservarlo en tu USB.'
                : 'Exportación cancelada.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            e is BackupFormatException
                ? e.message
                : 'No se pudo exportar el respaldo cifrado: $e',
          ),
        ),
      );
    }
  }

  Future<void> _importEncryptedBackup() async {
    final auth = context.read<AuthController>();
    final messenger = ScaffoldMessenger.of(context);
    String? rawContent;
    try {
      rawContent = await auth.runWithExternalPickerGuard(
        () => widget.backupFileService.openBackupFile(),
      );
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('No se pudo leer el archivo: $e')),
      );
      return;
    }

    if (rawContent == null || !mounted) return;
    if (!EncryptedBackupService.isValidBackupEnvelope(rawContent)) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'El archivo seleccionado no es un respaldo cifrado (.lockbox) válido.',
          ),
        ),
      );
      return;
    }

    final password = await showDialog<String>(
      context: context,
      builder: (_) => const _ImportBackupPasswordDialog(),
    );
    if (password == null || !mounted) return;

    try {
      final summary = await auth.importEncryptedBackupContent(
        rawContent,
        password,
      );
      if (!mounted) return;
      final catText = summary.importedCategories > 0
          ? ', ${summary.importedCategories} categorías nuevas'
          : '';
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Respaldo importado: ${summary.importedCredentials} importadas, '
            '${summary.skippedDuplicates} omitidas por existir$catText.',
          ),
        ),
      );
    } on BackupAuthException catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } on BackupFormatException catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('No se pudo importar el respaldo: $e')),
      );
    }
  }

  Future<void> _openCredentialActionsSheet(Credential cred) async {
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 540),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            0,
            AppSpacing.md,
            AppSpacing.md,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.xs,
                ),
                leading: ServiceAvatar(
                  sitioWeb: cred.sitioWeb,
                  categoria: cred.categoria,
                  size: AppSizes.avatarMd,
                ),
                title: Text(
                  cred.sitioWeb,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.titleMedium,
                ),
                subtitle: Text(
                  cred.loginUser,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodySmall,
                ),
              ),
              const Divider(),
              ListTile(
                leading: Icon(Icons.copy_rounded, color: colors.brandPrimary),
                title: const Text('Copiar contraseña'),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _copiarPassword(cred);
                },
              ),
              ListTile(
                leading: Icon(
                  Icons.open_in_new_rounded,
                  color: colors.textSecondary,
                ),
                title: const Text('Ver detalle'),
                onTap: () {
                  Navigator.pop(sheetContext);
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => CredentialDetailScreen(credential: cred),
                    ),
                  );
                },
              ),
              ListTile(
                leading: Icon(
                  Icons.delete_outline_rounded,
                  color: colors.danger,
                ),
                title: Text(
                  'Eliminar credencial',
                  style: TextStyle(color: colors.danger),
                ),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _eliminarCredencial(cred);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openVaultOptionsSheet() async {
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;
    final auth = context.read<AuthController>();
    final themeController = LockboxThemeScope.maybeOf(context);
    final isDark = context.isDarkTheme;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 540),
      builder: (sheetContext) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.85,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              0,
              AppSpacing.md,
              AppSpacing.md,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.xs,
                    vertical: AppSpacing.xxs,
                  ),
                  child: Text(
                    'OPCIONES DE BÓVEDA',
                    style: textTheme.labelSmall,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                ListTile(
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  leading: Icon(
                    Icons.category_outlined,
                    color: colors.brandPrimary,
                  ),
                  title: const Text('Administrar categorías'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _openManageCategoriesDialog();
                  },
                ),
                ListTile(
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  leading: Icon(
                    Icons.computer_rounded,
                    color: colors.textSecondary,
                  ),
                  title: const Text('Configurar conexión con PC'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _openPcBridgeConfigDialog();
                  },
                ),
                const Divider(),
                ListTile(
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  leading: Icon(
                    Icons.upload_file_rounded,
                    color: colors.textSecondary,
                  ),
                  title: const Text('Exportar respaldo (.lockbox)'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _exportEncryptedBackup();
                  },
                ),
                ListTile(
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  leading: Icon(
                    Icons.download_rounded,
                    color: colors.textSecondary,
                  ),
                  title: const Text('Importar respaldo (.lockbox)'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _importEncryptedBackup();
                  },
                ),
                if (_biometricHardwareAvailable || themeController != null)
                  const Divider(),
                if (_biometricHardwareAvailable)
                  ListTile(
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    leading: Icon(
                      auth.isBiometricEnabled
                          ? Icons.fingerprint_rounded
                          : Icons.fingerprint_outlined,
                      color: auth.isBiometricEnabled
                          ? colors.brandPrimary
                          : colors.textSecondary,
                    ),
                    title: Text(
                      auth.isBiometricEnabled
                          ? 'Desactivar biometría'
                          : 'Activar biometría',
                    ),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      _toggleBiometricUnlock();
                    },
                  ),
                if (themeController != null)
                  ListTile(
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    leading: Icon(
                      isDark
                          ? Icons.light_mode_outlined
                          : Icons.dark_mode_outlined,
                      color: colors.textSecondary,
                    ),
                    title: const Text('Cambiar tema (Oscuro/Claro)'),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      themeController.toggleLightDark(
                        Theme.of(context).brightness,
                      );
                    },
                  ),
                const Divider(),
                ListTile(
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  leading: Icon(Icons.logout_rounded, color: colors.danger),
                  title: Text(
                    'Cerrar sesión',
                    style: TextStyle(color: colors.danger),
                  ),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    context.read<AuthController>().logout();
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Color _statusColor(VaultSyncStatus status, LockboxColors colors) {
    if (status == VaultSyncStatus.conflict) return colors.warning;
    if (status == VaultSyncStatus.localProtected ||
        status == VaultSyncStatus.synced ||
        status == VaultSyncStatus.unlocked ||
        status == VaultSyncStatus.offline ||
        status == VaultSyncStatus.pendingSync) {
      return colors.success;
    }
    return colors.textSecondary;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;
    final (credentials, allCategories, syncStatus, syncStatusLabel) = context
        .select<AuthController,
            (List<Credential>, List<String>, VaultSyncStatus, String)>(
      (a) => (a.credentials, a.allCategories, a.syncStatus, a.syncStatusLabel),
    );
    final categorias = ['Todas', ...allCategories];
    if (_categoriaSeleccionada != 'Todas' &&
        !categorias.any(
          (c) => c.toLowerCase() == _categoriaSeleccionada.toLowerCase(),
        )) {
      _categoriaSeleccionada = 'Todas';
    }
    final filtradas = _filtrar(credentials);

    return Scaffold(
      floatingActionButton: Semantics(
        button: true,
        label: 'Nueva credencial',
        child: FloatingActionButton(
          onPressed: () {
            Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const AddCredentialScreen()),
            );
          },
          child: const Icon(Icons.add_rounded),
        ),
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth >= AppBreakpoints.compact;
          final horizontalPadding = isWide
              ? math.max(
                  AppSpacing.lg,
                  (constraints.maxWidth - AppBreakpoints.vaultMaxWidth) / 2,
                )
              : AppSpacing.md;

          return RefreshIndicator(
            onRefresh: _syncWithPc,
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverAppBar(
                  pinned: true,
                  toolbarHeight: 74,
                  backgroundColor: colors.background,
                  surfaceTintColor: Colors.transparent,
                  titleSpacing: horizontalPadding,
                  title: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Mi Bóveda',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.titleLarge,
                      ),
                      const SizedBox(height: 3),
                      SecurityStatusPill(
                        label: syncStatusLabel,
                        color: _statusColor(syncStatus, colors),
                      ),
                    ],
                  ),
                  actions: [
                    IconButton(
                      tooltip: 'Sincronizar con PC',
                      icon: Icon(
                        Icons.sync_rounded,
                        color: colors.textSecondary,
                      ),
                      onPressed: _syncWithPc,
                    ),
                    IconButton(
                      tooltip: 'Bloquear bóveda',
                      icon: Icon(
                        Icons.lock_outline_rounded,
                        color: colors.textSecondary,
                      ),
                      onPressed: () => context.read<AuthController>().lock(),
                    ),
                    Padding(
                      padding: EdgeInsets.only(
                        right: math.max(0, horizontalPadding - AppSpacing.xs),
                      ),
                      child: IconButton(
                        tooltip: 'Opciones de bóveda',
                        icon: Icon(
                          Icons.tune_rounded,
                          color: colors.textSecondary,
                        ),
                        onPressed: _openVaultOptionsSheet,
                      ),
                    ),
                  ],
                ),
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalPadding,
                    AppSpacing.xs,
                    horizontalPadding,
                    AppSpacing.sm,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextField(
                          controller: _searchController,
                          style: textTheme.bodyLarge,
                          decoration: InputDecoration(
                            hintText: 'Buscar credenciales...',
                            prefixIcon: Icon(
                              Icons.search_rounded,
                              color: colors.brandPrimary,
                            ),
                            suffixIcon: _query.isNotEmpty
                                ? IconButton(
                                    tooltip: 'Limpiar búsqueda',
                                    icon: const Icon(Icons.close_rounded),
                                    onPressed: () {
                                      _searchController.clear();
                                      setState(() => _query = '');
                                    },
                                  )
                                : null,
                            fillColor: colors.surfaceCard,
                            border: OutlineInputBorder(
                              borderRadius: AppRadius.xlAll,
                              borderSide: BorderSide(
                                color: colors.borderSubtle.withValues(
                                  alpha: context.isDarkTheme ? 0.65 : 0.85,
                                ),
                              ),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: AppRadius.xlAll,
                              borderSide: BorderSide(
                                color: colors.borderSubtle.withValues(
                                  alpha: context.isDarkTheme ? 0.65 : 0.85,
                                ),
                              ),
                            ),
                          ),
                          onChanged: (val) => setState(() => _query = val),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        if (isWide)
                          Wrap(
                            spacing: AppSpacing.xs,
                            runSpacing: AppSpacing.xs,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              ...categorias.map((cat) {
                                final isSelected =
                                    cat == _categoriaSeleccionada;
                                return ChoiceChip(
                                  label: Text(cat),
                                  selected: isSelected,
                                  showCheckmark: false,
                                  side: BorderSide(
                                    color: isSelected
                                        ? colors.brandPrimary
                                        : colors.borderSubtle.withValues(
                                            alpha: 0.75,
                                          ),
                                  ),
                                  onSelected: (selected) {
                                    if (selected) {
                                      setState(
                                        () => _categoriaSeleccionada = cat,
                                      );
                                    }
                                  },
                                );
                              }),
                              ActionChip(
                                avatar: Icon(
                                  Icons.folder_open_rounded,
                                  size: 16,
                                  color: colors.brandPrimary,
                                ),
                                label: Text(
                                  'Categorías',
                                  style: textTheme.labelLarge?.copyWith(
                                    fontSize: 13,
                                    color: colors.textPrimary,
                                  ),
                                ),
                                backgroundColor: colors.surfaceCard,
                                side: BorderSide(
                                  color: colors.borderSubtle
                                      .withValues(alpha: 0.8),
                                ),
                                onPressed: _openManageCategoriesDialog,
                              ),
                            ],
                          )
                        else
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                ...categorias.map((cat) {
                                  final isSelected =
                                      cat == _categoriaSeleccionada;
                                  return Padding(
                                    padding: const EdgeInsets.only(
                                      right: AppSpacing.xs,
                                    ),
                                    child: ChoiceChip(
                                      label: Text(cat),
                                      selected: isSelected,
                                      showCheckmark: false,
                                      side: BorderSide(
                                        color: isSelected
                                            ? colors.brandPrimary
                                            : colors.borderSubtle.withValues(
                                                alpha: 0.75,
                                              ),
                                      ),
                                      onSelected: (selected) {
                                        if (selected) {
                                          setState(
                                            () => _categoriaSeleccionada = cat,
                                          );
                                        }
                                      },
                                    ),
                                  );
                                }),
                                ActionChip(
                                  avatar: Icon(
                                    Icons.folder_open_rounded,
                                    size: 16,
                                    color: colors.brandPrimary,
                                  ),
                                  label: Text(
                                    'Categorías',
                                    style: textTheme.labelLarge?.copyWith(
                                      fontSize: 13,
                                      color: colors.textPrimary,
                                    ),
                                  ),
                                  backgroundColor: colors.surfaceCard,
                                  side: BorderSide(
                                    color: colors.borderSubtle
                                        .withValues(alpha: 0.8),
                                  ),
                                  onPressed: _openManageCategoriesDialog,
                                ),
                              ],
                            ),
                          ),
                        if (credentials.isNotEmpty) ...[
                          const SizedBox(height: AppSpacing.md),
                          Text(
                            '${filtradas.length} ${filtradas.length == 1 ? 'CREDENCIAL' : 'CREDENCIALES'}',
                            style: textTheme.labelSmall,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (credentials.isEmpty)
                  SliverToBoxAdapter(
                    child: VaultEmptyState(
                      icon: Icons.lock_outline_rounded,
                      title: 'No tienes credenciales guardadas.',
                      subtitle:
                          'Añade tu primera contraseña para cifrarla con AES-256-GCM en este dispositivo.',
                      actionLabel: 'Añadir credencial',
                      onAction: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => const AddCredentialScreen(),
                          ),
                        );
                      },
                    ),
                  )
                else if (filtradas.isEmpty)
                  SliverToBoxAdapter(
                    child: VaultEmptyState(
                      icon: Icons.search_off_rounded,
                      title: 'Sin resultados para la búsqueda.',
                      subtitle:
                          'Prueba con otro término o selecciona "Todas".',
                      actionLabel: 'Limpiar filtros',
                      actionIcon: Icons.filter_alt_off_rounded,
                      onAction: () {
                        _searchController.clear();
                        setState(() {
                          _query = '';
                          _categoriaSeleccionada = 'Todas';
                        });
                      },
                    ),
                  )
                else if (isWide)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      horizontalPadding,
                      0,
                      horizontalPadding,
                      96,
                    ),
                    sliver: SliverGrid.builder(
                      gridDelegate:
                          SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 460,
                        mainAxisExtent: math.max(
                          96.0,
                          92.0 * MediaQuery.textScalerOf(context).scale(1.0),
                        ),
                        crossAxisSpacing: AppSpacing.sm,
                        mainAxisSpacing: AppSpacing.sm,
                      ),
                      itemCount: filtradas.length,
                      itemBuilder: (context, index) {
                        final cred = filtradas[index];
                        return _CredentialCard(
                          cred: cred,
                          isDeleting: _eliminando.contains(cred.id),
                          isGridTile: true,
                          onTap: () {
                            Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => CredentialDetailScreen(
                                  credential: cred,
                                ),
                              ),
                            );
                          },
                          onLongPress: () => _openCredentialActionsSheet(cred),
                          onCopy: () => _copiarPassword(cred),
                        );
                      },
                    ),
                  )
                else
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      horizontalPadding,
                      0,
                      horizontalPadding,
                      96,
                    ),
                    sliver: SliverList.builder(
                      itemCount: filtradas.length,
                      itemBuilder: (context, index) {
                        final cred = filtradas[index];
                        return _CredentialCard(
                          cred: cred,
                          isDeleting: _eliminando.contains(cred.id),
                          onTap: () {
                            Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => CredentialDetailScreen(
                                  credential: cred,
                                ),
                              ),
                            );
                          },
                          onLongPress: () => _openCredentialActionsSheet(cred),
                          onCopy: () => _copiarPassword(cred),
                        );
                      },
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _ManageCategoriesDialog extends StatefulWidget {
  const _ManageCategoriesDialog();

  @override
  State<_ManageCategoriesDialog> createState() =>
      _ManageCategoriesDialogState();
}

class _ManageCategoriesDialogState extends State<_ManageCategoriesDialog> {
  final _newCatController = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _newCatController.dispose();
    super.dispose();
  }

  Future<void> _addCategory() async {
    final name = _newCatController.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Ingresa un nombre de categoría.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await context.read<AuthController>().addCustomCategory(name);
      if (!mounted) return;
      _newCatController.clear();
    } catch (e) {
      if (!mounted) return;
      setState(
        () => _error = e.toString().replaceFirst('Invalid argument(s): ', ''),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _renameCategory(String oldName) async {
    final newName = await showDialog<String>(
      context: context,
      builder: (_) => _RenameCategoryDialog(initialName: oldName),
    );

    if (newName == null || newName.isEmpty || newName == oldName || !mounted) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await context
          .read<AuthController>()
          .renameCustomCategory(oldName, newName);
    } catch (e) {
      if (!mounted) return;
      setState(
        () => _error = e.toString().replaceFirst('Invalid argument(s): ', ''),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteCategory(String name) async {
    final colors = context.lockboxColors;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Eliminar categoría'),
        content: Text(
          '¿Eliminar "$name"? Las credenciales en esta categoría se reasignarán a "Otros".',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: colors.danger,
              foregroundColor: colors.onDanger,
            ),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );

    if (confirm != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await context.read<AuthController>().deleteCustomCategory(name);
    } catch (e) {
      if (!mounted) return;
      setState(
        () => _error = e.toString().replaceFirst('Invalid argument(s): ', ''),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;
    final auth = context.watch<AuthController>();
    final customOnly = auth.allCategories
        .where((c) => !auth.isDefaultCategory(c))
        .toList();

    final screenWidth = MediaQuery.sizeOf(context).width;
    final isCompactWidth = screenWidth < 380;

    return AlertDialog(
      scrollable: true,
      title: const Text('Categorías personalizadas'),
      actionsOverflowAlignment: OverflowBarAlignment.end,
      actionsOverflowButtonSpacing: AppSpacing.xs,
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SizedBox(
          width: math.min(screenWidth - 64, 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (isCompactWidth)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: _newCatController,
                      enabled: !_busy,
                      decoration: const InputDecoration(
                        hintText: 'Nueva categoría...',
                        isDense: true,
                      ),
                      onSubmitted: (_) => _addCategory(),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    FilledButton(
                      onPressed: _busy ? null : _addCategory,
                      child: const Text('Crear'),
                    ),
                  ],
                )
              else
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _newCatController,
                        enabled: !_busy,
                        decoration: const InputDecoration(
                          hintText: 'Nueva categoría...',
                          isDense: true,
                        ),
                        onSubmitted: (_) => _addCategory(),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    FilledButton(
                      onPressed: _busy ? null : _addCategory,
                      child: const Text('Crear'),
                    ),
                  ],
                ),
              if (_error != null) ...[
                const SizedBox(height: AppSpacing.xs),
                LockboxAlertBanner(message: _error!),
              ],
              const SizedBox(height: AppSpacing.md),
              if (customOnly.isEmpty)
                Text(
                  'Aún no tienes categorías personalizadas. Se cifran con tu clave de bóveda (VEK).',
                  style: textTheme.bodySmall,
                )
              else
                ...customOnly.map(
                  (cat) => Material(
                    color: Colors.transparent,
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        Icons.label_outline_rounded,
                        color: colors.brandPrimary,
                      ),
                      title: Text(cat, style: textTheme.bodyMedium),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Renombrar',
                            icon: Icon(
                              Icons.edit_outlined,
                              size: 19,
                              color: colors.textSecondary,
                            ),
                            onPressed: _busy ? null : () => _renameCategory(cat),
                          ),
                          IconButton(
                            tooltip: 'Eliminar',
                            icon: Icon(
                              Icons.delete_outline_rounded,
                              size: 19,
                              color: colors.danger,
                            ),
                            onPressed: _busy ? null : () => _deleteCategory(cat),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cerrar'),
        ),
      ],
    );
  }
}

/// Diálogo con ciclo de vida propio para evitar `TextEditingController`
/// liberado durante la animación de cierre de la ruta modal.
class _RenameCategoryDialog extends StatefulWidget {
  final String initialName;

  const _RenameCategoryDialog({required this.initialName});

  @override
  State<_RenameCategoryDialog> createState() => _RenameCategoryDialogState();
}

class _RenameCategoryDialogState extends State<_RenameCategoryDialog> {
  late final TextEditingController _controller;
  String? _dialogError;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialName);
  }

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
      title: const Text('Renombrar categoría'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        onSubmitted: (_) => _confirm(),
        decoration: InputDecoration(
          labelText: 'Nuevo nombre',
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
          child: const Text('Renombrar'),
        ),
      ],
    );
  }
}

/// Diálogo con ciclo de vida propio para pedir y confirmar la contraseña
/// de un respaldo cifrado `.lockbox` portable (evita dispose prematuro).
class _ExportBackupPasswordDialog extends StatefulWidget {
  const _ExportBackupPasswordDialog();

  @override
  State<_ExportBackupPasswordDialog> createState() =>
      _ExportBackupPasswordDialogState();
}

class _ExportBackupPasswordDialogState
    extends State<_ExportBackupPasswordDialog> {
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  bool _obscure = true;
  String? _error;

  @override
  void dispose() {
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  void _confirm() {
    final pwd = _passwordController.text;
    final confirm = _confirmController.text;
    if (pwd.length < 8) {
      setState(
        () => _error = 'Usa una contraseña de al menos 8 caracteres.',
      );
      return;
    }
    if (pwd != confirm) {
      setState(() => _error = 'Las contraseñas no coinciden.');
      return;
    }
    Navigator.of(context).pop(pwd);
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return AlertDialog(
      scrollable: true,
      title: const Text('Exportar respaldo cifrado'),
      actionsOverflowAlignment: OverflowBarAlignment.end,
      actionsOverflowButtonSpacing: AppSpacing.xs,
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'El archivo .lockbox se cifra con AES-256-GCM y Argon2id antes de guardarse en tu USB o Descargas. No podrás restaurarlo si olvidas esta contraseña.',
            style: textTheme.bodySmall,
          ),
          const SizedBox(height: AppSpacing.sm + 2),
          TextField(
            controller: _passwordController,
            obscureText: _obscure,
            autofocus: true,
            decoration: InputDecoration(
              labelText: 'Contraseña del respaldo',
              suffixIcon: IconButton(
                tooltip: _obscure ? 'Mostrar' : 'Ocultar',
                icon: Icon(
                  _obscure
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                ),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          TextField(
            controller: _confirmController,
            obscureText: _obscure,
            onSubmitted: (_) => _confirm(),
            decoration: const InputDecoration(
              labelText: 'Confirmar contraseña',
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: AppSpacing.sm),
            LockboxAlertBanner(message: _error!),
          ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _confirm,
          child: const Text('Exportar'),
        ),
      ],
    );
  }
}

/// Diálogo con ciclo de vida propio para introducir la contraseña del archivo
/// `.lockbox` al restaurar/importar credenciales desde un USB.
class _ImportBackupPasswordDialog extends StatefulWidget {
  const _ImportBackupPasswordDialog();

  @override
  State<_ImportBackupPasswordDialog> createState() =>
      _ImportBackupPasswordDialogState();
}

class _ImportBackupPasswordDialogState
    extends State<_ImportBackupPasswordDialog> {
  final _passwordController = TextEditingController();
  bool _obscure = true;
  String? _error;

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  void _confirm() {
    final pwd = _passwordController.text;
    if (pwd.isEmpty) {
      setState(() => _error = 'Ingresa la contraseña del respaldo.');
      return;
    }
    Navigator.of(context).pop(pwd);
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return AlertDialog(
      scrollable: true,
      title: const Text('Importar respaldo cifrado'),
      actionsOverflowAlignment: OverflowBarAlignment.end,
      actionsOverflowButtonSpacing: AppSpacing.xs,
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Ingresa la contraseña con la que creaste este archivo .lockbox. Las credenciales existentes no se duplicarán.',
            style: textTheme.bodySmall,
          ),
          const SizedBox(height: AppSpacing.sm + 2),
          TextField(
            controller: _passwordController,
            obscureText: _obscure,
            autofocus: true,
            onSubmitted: (_) => _confirm(),
            decoration: InputDecoration(
              labelText: 'Contraseña del respaldo',
              errorText: _error,
              suffixIcon: IconButton(
                tooltip: _obscure ? 'Mostrar' : 'Ocultar',
                icon: Icon(
                  _obscure
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                ),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _confirm,
          child: const Text('Importar'),
        ),
      ],
    );
  }
}

class _PcBridgeConfigDialog extends StatefulWidget {
  const _PcBridgeConfigDialog();

  @override
  State<_PcBridgeConfigDialog> createState() => _PcBridgeConfigDialogState();
}

class _PcBridgeConfigDialogState extends State<_PcBridgeConfigDialog> {
  late final TextEditingController _urlController;
  bool _testing = false;
  bool _saving = false;
  String? _statusMessage;
  bool _statusOk = false;

  @override
  void initState() {
    super.initState();
    final initialUrl = context.read<AuthController>().pcBridgeUrl;
    _urlController = TextEditingController(text: initialUrl);
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _testConnection() async {
    setState(() {
      _testing = true;
      _statusMessage = null;
    });
    try {
      final ok = await context
          .read<AuthController>()
          .testPcBridgeConnection(overrideUrl: _urlController.text);
      if (!mounted) return;
      setState(() {
        _statusOk = ok;
        _statusMessage = ok
            ? '✓ Lockbox PC detectado y listo para sincronizar.'
            : '✗ No se detectó Lockbox PC en esa dirección.';
      });
    } on FormatException catch (e) {
      if (!mounted) return;
      setState(() {
        _statusOk = false;
        _statusMessage = e.message;
      });
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _statusMessage = null;
    });
    try {
      await context.read<AuthController>().setPcBridgeUrl(_urlController.text);
      if (!mounted) return;
      Navigator.of(context).pop();
    } on FormatException catch (e) {
      if (!mounted) return;
      setState(() {
        _statusOk = false;
        _statusMessage = e.message;
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return AlertDialog(
      scrollable: true,
      title: const Text('Conexión local con PC'),
      actionsOverflowAlignment: OverflowBarAlignment.end,
      actionsOverflowButtonSpacing: AppSpacing.xs,
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Ingresa la dirección que muestra Lockbox PC abajo en su barra de puente local (solo red Wi-Fi privada o cable USB).',
            style: textTheme.bodySmall,
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: [
              ActionChip(
                label: const Text('Cable USB'),
                onPressed: () {
                  _urlController.text = 'http://127.0.0.1:5000';
                  setState(() => _statusMessage = null);
                },
              ),
              ActionChip(
                label: const Text('Ejemplo Wi-Fi'),
                onPressed: () {
                  _urlController.text = 'http://192.168.1.100:5000';
                  setState(() => _statusMessage = null);
                },
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          TextField(
            controller: _urlController,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'Dirección IP / URL del PC',
              hintText: 'http://192.168.1.45:5000',
            ),
          ),
          const SizedBox(height: AppSpacing.xs + 2),
          OutlinedButton.icon(
            onPressed: (_testing || _saving) ? null : _testConnection,
            icon: _testing
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.wifi_find_rounded, size: 18),
            label: const Text('Probar conexión'),
          ),
          if (_statusMessage != null) ...[
            const SizedBox(height: AppSpacing.xs + 2),
            LockboxAlertBanner(
              message: _statusMessage!,
              tone: _statusOk
                  ? LockboxAlertTone.success
                  : LockboxAlertTone.warning,
            ),
          ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: const Text('Guardar'),
        ),
      ],
    );
  }
}

class _PcPairingPasswordDialog extends StatefulWidget {
  const _PcPairingPasswordDialog();

  @override
  State<_PcPairingPasswordDialog> createState() =>
      _PcPairingPasswordDialogState();
}

class _PcPairingPasswordDialogState extends State<_PcPairingPasswordDialog> {
  final _passwordController = TextEditingController();
  bool _obscure = true;
  String? _error;

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  void _confirm() {
    final pwd = _passwordController.text;
    if (pwd.isEmpty) {
      setState(() => _error = 'Ingresa tu contraseña maestra.');
      return;
    }
    Navigator.of(context).pop(pwd);
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return AlertDialog(
      scrollable: true,
      title: const Text('Vincular con Lockbox PC'),
      actionsOverflowAlignment: OverflowBarAlignment.end,
      actionsOverflowButtonSpacing: AppSpacing.xs,
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Lockbox PC detectado. Confirma tu Contraseña Maestra una sola vez para vincular tu bóveda cifrada con esta laptop.',
            style: textTheme.bodySmall,
          ),
          const SizedBox(height: AppSpacing.sm + 2),
          TextField(
            controller: _passwordController,
            obscureText: _obscure,
            autofocus: true,
            onSubmitted: (_) => _confirm(),
            decoration: InputDecoration(
              labelText: 'Contraseña maestra',
              errorText: _error,
              suffixIcon: IconButton(
                tooltip: _obscure ? 'Mostrar' : 'Ocultar',
                icon: Icon(
                  _obscure
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                ),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _confirm,
          child: const Text('Vincular y sincronizar'),
        ),
      ],
    );
  }
}

class _CredentialCard extends StatelessWidget {
  final Credential cred;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onCopy;
  final bool isDeleting;
  final bool isGridTile;

  const _CredentialCard({
    required this.cred,
    required this.onTap,
    required this.onLongPress,
    required this.onCopy,
    this.isDeleting = false,
    this.isGridTile = false,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;
    final isDark = context.isDarkTheme;
    final hasNotes = cred.notas != null && cred.notas!.trim().isNotEmpty;

    final card = Container(
      margin: isGridTile
          ? EdgeInsets.zero
          : const EdgeInsets.only(bottom: AppSpacing.sm),
      decoration: BoxDecoration(
        color: colors.surfaceCard,
        borderRadius: AppRadius.lgAll,
        border: Border.all(
          color: colors.borderSubtle.withValues(alpha: isDark ? 0.65 : 0.85),
          width: 0.9,
        ),
        boxShadow: isDark ? AppShadows.none : AppShadows.lightCard,
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: AppRadius.lgAll,
        child: InkWell(
          borderRadius: AppRadius.lgAll,
          onTap: isDeleting ? null : onTap,
          onLongPress: isDeleting ? null : onLongPress,
          onSecondaryTap: isDeleting ? null : onLongPress,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.sm + 2,
              AppSpacing.sm,
              AppSpacing.xs,
              AppSpacing.sm,
            ),
            child: Row(
              children: [
                ServiceAvatar(
                  sitioWeb: cred.sitioWeb,
                  categoria: cred.categoria,
                  size: AppSizes.avatarMd,
                  heroTag: 'service_avatar_${cred.id}',
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              cred.sitioWeb,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.titleMedium?.copyWith(
                                fontSize: 15,
                              ),
                            ),
                          ),
                          if (hasNotes && !isDeleting) ...[
                            const SizedBox(width: 4),
                            Tooltip(
                              message: 'Tiene notas cifradas',
                              child: Icon(
                                Icons.sticky_note_2_outlined,
                                size: 14,
                                color: colors.textTertiary,
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        isDeleting ? 'Eliminando credencial...' : cred.loginUser,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodySmall?.copyWith(
                          color:
                              isDeleting ? colors.warning : colors.textSecondary,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
                if (isDeleting)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: AppSpacing.md),
                    child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                else
                  AnimatedCopyIconButton(
                    tooltip: 'Copiar contraseña',
                    onCopy: onCopy,
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    return RepaintBoundary(
      child: isDeleting ? Opacity(opacity: 0.55, child: card) : card,
    );
  }
}
