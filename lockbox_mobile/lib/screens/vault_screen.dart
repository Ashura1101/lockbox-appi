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
import '../widgets/kinetic_vault_widgets.dart';
import '../widgets/lockbox_section_card.dart';
import '../widgets/password_strength.dart';
import '../widgets/service_avatar.dart';
import '../widgets/vault_empty_state.dart';
import 'add_credential_screen.dart';
import 'credential_detail_screen.dart';
import 'password_generator_dialog.dart';

/// Pantalla principal que muestra la bóveda de credenciales E2EE
/// con diseño "Kinetic Vault" (Revolut × Linear Mobile, oscuro + claro).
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
  bool _soloPorMejorar = false;
  bool _biometricHardwareAvailable = false;
  int _activeTabIndex = 0;
  final Set<String> _eliminando = <String>{};

  List<Credential>? _cachedSource;
  String _cachedQuery = '';
  String _cachedCategory = 'Todas';
  bool _cachedSoloPorMejorar = false;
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
        _cachedCategory == _categoriaSeleccionada &&
        _cachedSoloPorMejorar == _soloPorMejorar) {
      return _cachedFiltered;
    }
    final q = _query.trim().toLowerCase();
    final catFilter = _categoriaSeleccionada.trim().toLowerCase();
    final filtered = credenciales.where((cred) {
      final coincideFortaleza = !_soloPorMejorar ||
          evaluatePasswordStrength(cred.password).label != 'Fuerte';
      final coincideCategoria = _categoriaSeleccionada == 'Todas' ||
          (cred.categoria ?? '').trim().toLowerCase() == catFilter;
      final coincideTexto = q.isEmpty ||
          cred.sitioWeb.toLowerCase().contains(q) ||
          cred.loginUser.toLowerCase().contains(q) ||
          (cred.notas ?? '').toLowerCase().contains(q);
      return coincideFortaleza && coincideCategoria && coincideTexto;
    }).toList();
    _cachedSource = credenciales;
    _cachedQuery = _query;
    _cachedCategory = _categoriaSeleccionada;
    _cachedSoloPorMejorar = _soloPorMejorar;
    _cachedFiltered = filtered;
    return filtered;
  }

  Future<void> _copiarPassword(Credential cred) async {
    await _copiarTextoSeguro(cred.password);
  }

  Future<void> _copiarTextoSeguro(String value) async {
    await _clipboard.copyWithAutoClear(
      value,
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

  Future<void> _openVerifyRecoveryKeyDialog() async {
    await showDialog<void>(
      context: context,
      builder: (context) => const _VerifyRecoveryKeyDialog(),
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

  void _openSettingsTab() {
    FocusScope.of(context).unfocus();
    setState(() => _activeTabIndex = 2);
  }

  Widget _buildVaultAppBar({
    required String title,
    required double horizontalPadding,
    required LockboxColors colors,
    required TextTheme textTheme,
    required VaultSyncStatus syncStatus,
    required String syncStatusLabel,
  }) {
    return SliverAppBar(
      pinned: true,
      toolbarHeight: 72,
      backgroundColor: colors.background,
      surfaceTintColor: Colors.transparent,
      titleSpacing: horizontalPadding,
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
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
              color: _activeTabIndex == 2
                  ? colors.brandPrimary
                  : colors.textSecondary,
            ),
            onPressed: _openSettingsTab,
          ),
        ),
      ],
    );
  }

  Widget _buildSettingsTab({
    required double horizontalPadding,
    required bool isWide,
    required LockboxColors colors,
    required TextTheme textTheme,
    required VaultSyncStatus syncStatus,
    required String syncStatusLabel,
    required int totalCredentials,
    required int totalCategories,
  }) {
    final auth = context.watch<AuthController>();
    final themeController = LockboxThemeScope.maybeOf(context);
    final isDark = context.isDarkTheme;
    final username = (auth.username ?? '').trim();
    final customCount = auth.allCategories
        .where((c) => !auth.isDefaultCategory(c))
        .length;
    final defaultCount = (totalCategories - customCount).clamp(0, totalCategories);

    final vaultConnectionCard = LockboxSectionCard(
      title: 'Bóveda y conexión',
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          _KineticSettingsTile(
            icon: Icons.category_outlined,
            iconColor: colors.brandPrimary,
            title: 'Administrar categorías',
            subtitle: '$customCount personalizadas · $defaultCount del sistema',
            onTap: _openManageCategoriesDialog,
          ),
          const Divider(height: 1),
          _KineticSettingsTile(
            icon: Icons.computer_rounded,
            iconColor: colors.textSecondary,
            title: 'Configurar conexión con PC',
            subtitle: auth.pcBridgeUrl,
            onTap: _openPcBridgeConfigDialog,
          ),
        ],
      ),
    );

    final backupsCard = LockboxSectionCard(
      title: 'Respaldos cifrados',
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          _KineticSettingsTile(
            icon: Icons.upload_file_rounded,
            iconColor: colors.textSecondary,
            title: 'Exportar respaldo (.lockbox)',
            subtitle: 'Archivo portátil AES-256-GCM',
            onTap: _exportEncryptedBackup,
          ),
          const Divider(height: 1),
          _KineticSettingsTile(
            icon: Icons.download_rounded,
            iconColor: colors.textSecondary,
            title: 'Importar respaldo (.lockbox)',
            subtitle: 'Restaurar sin duplicar claves',
            onTap: _importEncryptedBackup,
          ),
        ],
      ),
    );

    final securityTiles = <Widget>[
      if (auth.isE2EE)
        _KineticSettingsTile(
          icon: Icons.verified_user_outlined,
          iconColor: colors.brandPrimary,
          title: 'Verificar Recovery Key',
          subtitle: 'Comprobar clave sin modificar la bóveda',
          onTap: _openVerifyRecoveryKeyDialog,
        ),
      if (_biometricHardwareAvailable)
        _KineticSettingsTile(
          icon: auth.isBiometricEnabled
              ? Icons.fingerprint_rounded
              : Icons.fingerprint_outlined,
          iconColor: auth.isBiometricEnabled
              ? colors.brandPrimary
              : colors.textSecondary,
          title: auth.isBiometricEnabled
              ? 'Desactivar biometría'
              : 'Activar biometría',
          trailingPill: auth.isBiometricEnabled ? 'Activa' : 'Inactiva',
          trailingPillColor: auth.isBiometricEnabled
              ? colors.success
              : colors.textSecondary,
          onTap: _toggleBiometricUnlock,
        ),
      if (themeController != null)
        _KineticSettingsTile(
          icon: isDark
              ? Icons.light_mode_outlined
              : Icons.dark_mode_outlined,
          iconColor: colors.textSecondary,
          title: 'Cambiar tema (Oscuro/Claro)',
          trailingPill: isDark ? 'Oscuro' : 'Claro',
          trailingPillColor: colors.brandPrimary,
          onTap: () => themeController.toggleLightDark(
            Theme.of(context).brightness,
          ),
        ),
    ];

    final securityAppearanceCard = securityTiles.isNotEmpty
        ? LockboxSectionCard(
            title: 'Seguridad y apariencia',
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (var i = 0; i < securityTiles.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  securityTiles[i],
                ],
              ],
            ),
          )
        : null;

    final sessionCard = LockboxSectionCard(
      title: 'Sesión',
      padding: EdgeInsets.zero,
      child: _KineticSettingsTile(
        icon: Icons.logout_rounded,
        iconColor: colors.danger,
        title: 'Cerrar sesión',
        titleColor: colors.danger,
        showChevron: false,
        onTap: () => context.read<AuthController>().logout(),
      ),
    );

    final profileHeader = LockboxSectionCard(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm + 2,
      ),
      child: Row(
        children: [
          const LockboxBrandMark(size: 40),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  username.isNotEmpty ? username : 'Bóveda personal',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.titleMedium,
                ),
                const SizedBox(height: 2),
                Text(
                  '$totalCredentials ${totalCredentials == 1 ? 'clave' : 'claves'} · $totalCategories categorías',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodySmall?.copyWith(
                    color: colors.textSecondary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );

    return CustomScrollView(
      slivers: [
        _buildVaultAppBar(
          title: 'Ajustes',
          horizontalPadding: horizontalPadding,
          colors: colors,
          textTheme: textTheme,
          syncStatus: syncStatus,
          syncStatusLabel: syncStatusLabel,
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            horizontalPadding,
            AppSpacing.xs,
            horizontalPadding,
            120,
          ),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                profileHeader,
                const SizedBox(height: AppSpacing.md),
                if (isWide)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            vaultConnectionCard,
                            if (securityAppearanceCard != null) ...[
                              const SizedBox(height: AppSpacing.md),
                              securityAppearanceCard,
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            backupsCard,
                            const SizedBox(height: AppSpacing.md),
                            sessionCard,
                          ],
                        ),
                      ),
                    ],
                  )
                else ...[
                  vaultConnectionCard,
                  const SizedBox(height: AppSpacing.md),
                  backupsCard,
                  if (securityAppearanceCard != null) ...[
                    const SizedBox(height: AppSpacing.md),
                    securityAppearanceCard,
                  ],
                  const SizedBox(height: AppSpacing.md),
                  sessionCard,
                ],
              ],
            ),
          ),
        ),
      ],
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
    final passwords = credentials.map((c) => c.password).toList();
    final healthPercent = computeVaultHealthPercent(passwords);
    final strongCount = passwords
        .where((p) => evaluatePasswordStrength(p).label == 'Fuerte')
        .length;
    final hasImprovable = strongCount < credentials.length;
    if (_soloPorMejorar && !hasImprovable) {
      _soloPorMejorar = false;
    }
    final filtradas = _filtrar(credentials);
    final isKeyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 80;

    return Scaffold(
      resizeToAvoidBottomInset: _activeTabIndex != 2,
      floatingActionButton: (_activeTabIndex == 0 && !isKeyboardOpen)
          ? Padding(
              padding: const EdgeInsets.only(bottom: 74),
              child: Semantics(
                button: true,
                label: 'Nueva credencial',
                child: FloatingActionButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const AddCredentialScreen(),
                      ),
                    );
                  },
                  child: const Icon(Icons.add_rounded),
                ),
              ),
            )
          : null,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth >= AppBreakpoints.compact;
          final horizontalPadding = isWide
              ? math.max(
                  AppSpacing.lg,
                  (constraints.maxWidth - AppBreakpoints.vaultMaxWidth) / 2,
                )
              : AppSpacing.md;

          return Stack(
            children: [
              if (_activeTabIndex == 2)
                _buildSettingsTab(
                  horizontalPadding: horizontalPadding,
                  isWide: isWide,
                  colors: colors,
                  textTheme: textTheme,
                  syncStatus: syncStatus,
                  syncStatusLabel: syncStatusLabel,
                  totalCredentials: credentials.length,
                  totalCategories: allCategories.length,
                )
              else if (_activeTabIndex == 1)
                CustomScrollView(
                  slivers: [
                    _buildVaultAppBar(
                      title: 'Generador',
                      horizontalPadding: horizontalPadding,
                      colors: colors,
                      textTheme: textTheme,
                      syncStatus: syncStatus,
                      syncStatusLabel: syncStatusLabel,
                    ),
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        horizontalPadding,
                        AppSpacing.sm,
                        horizontalPadding,
                        120,
                      ),
                      sliver: SliverToBoxAdapter(
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 560),
                            child: KineticPasswordGeneratorContent(
                              isEmbeddedTab: true,
                              primaryActionLabel: 'Copiar contraseña',
                              primaryActionIcon: Icons.copy_rounded,
                              onPrimaryAction: _copiarTextoSeguro,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                )
              else
                RefreshIndicator(
                  onRefresh: _syncWithPc,
                  child: CustomScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                      _buildVaultAppBar(
                        title: 'Mi Bóveda',
                        horizontalPadding: horizontalPadding,
                        colors: colors,
                        textTheme: textTheme,
                        syncStatus: syncStatus,
                        syncStatusLabel: syncStatusLabel,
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
                                    color: colors.textSecondary,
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
                                  fillColor: colors.inputSurface,
                                  border: OutlineInputBorder(
                                    borderRadius: AppRadius.pillAll,
                                    borderSide: BorderSide(
                                      color: colors.inputBorder,
                                      width: 1.0,
                                    ),
                                  ),
                                  enabledBorder: OutlineInputBorder(
                                    borderRadius: AppRadius.pillAll,
                                    borderSide: BorderSide(
                                      color: colors.inputBorder,
                                      width: 1.0,
                                    ),
                                  ),
                                  focusedBorder: OutlineInputBorder(
                                    borderRadius: AppRadius.pillAll,
                                    borderSide: BorderSide(
                                      color: colors.borderFocused,
                                      width: 1.5,
                                    ),
                                  ),
                                ),
                                onChanged: (val) =>
                                    setState(() => _query = val),
                              ),
                              const SizedBox(height: AppSpacing.md),
                              KineticVaultHealthBento(
                                healthPercent: healthPercent,
                                totalCredentials: credentials.length,
                                strongCount: strongCount,
                                isFilterActive: _soloPorMejorar,
                                onTap: (hasImprovable || _soloPorMejorar)
                                    ? () => setState(
                                          () => _soloPorMejorar =
                                              !_soloPorMejorar,
                                        )
                                    : null,
                              ),
                              const SizedBox(height: AppSpacing.md),
                              // Fila horizontal de acciones rápidas estilo Revolut
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Expanded(
                                    child: KineticQuickActionButton(
                                      icon: Icons.add_rounded,
                                      label: 'Nueva',
                                      onPressed: () {
                                        Navigator.of(context).push(
                                          MaterialPageRoute(
                                            builder: (_) =>
                                                const AddCredentialScreen(),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                  Expanded(
                                    child: KineticQuickActionButton(
                                      icon: Icons.auto_awesome_outlined,
                                      label: 'Generar',
                                      onPressed: () =>
                                          setState(() => _activeTabIndex = 1),
                                    ),
                                  ),
                                  Expanded(
                                    child: KineticQuickActionButton(
                                      icon: Icons.sync_rounded,
                                      label: 'Sincronizar',
                                      onPressed: _syncWithPc,
                                    ),
                                  ),
                                  Expanded(
                                    child: KineticQuickActionButton(
                                      icon: Icons.lock_outline_rounded,
                                      label: 'Bloquear',
                                      onPressed: () =>
                                          context.read<AuthController>().lock(),
                                    ),
                                  ),
                                ],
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
                                              : colors.borderSubtle,
                                        ),
                                        onSelected: (selected) {
                                          if (selected) {
                                            setState(
                                              () =>
                                                  _categoriaSeleccionada = cat,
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
                                      backgroundColor: colors.inputSurface,
                                      side: BorderSide(
                                        color: colors.borderSubtle,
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
                                                  : colors.borderSubtle,
                                            ),
                                            onSelected: (selected) {
                                              if (selected) {
                                                setState(
                                                  () => _categoriaSeleccionada =
                                                      cat,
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
                                        backgroundColor: colors.inputSurface,
                                        side: BorderSide(
                                          color: colors.borderSubtle,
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
                          child: Padding(
                            padding: const EdgeInsets.only(bottom: 112),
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
                          ),
                        )
                      else if (filtradas.isEmpty)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.only(bottom: 112),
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
                                  _soloPorMejorar = false;
                                });
                              },
                            ),
                          ),
                        )
                      else if (isWide)
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            horizontalPadding,
                            0,
                            horizontalPadding,
                            120,
                          ),
                          sliver: SliverGrid.builder(
                            gridDelegate:
                                SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: 460,
                              mainAxisExtent: math.max(
                                92.0,
                                88.0 *
                                    MediaQuery.textScalerOf(context).scale(1.0),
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
                                onLongPress: () =>
                                    _openCredentialActionsSheet(cred),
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
                            120,
                          ),
                          sliver: SliverList.builder(
                            itemCount: filtradas.length,
                            itemBuilder: (context, index) {
                              final cred = filtradas[index];
                              return _CredentialCard(
                                cred: cred,
                                isDeleting: _eliminando.contains(cred.id),
                                isFirstInGroup: index == 0,
                                isLastInGroup: index == filtradas.length - 1,
                                onTap: () {
                                  Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) => CredentialDetailScreen(
                                        credential: cred,
                                      ),
                                    ),
                                  );
                                },
                                onLongPress: () =>
                                    _openCredentialActionsSheet(cred),
                                onCopy: () => _copiarPassword(cred),
                              );
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              if (!isKeyboardOpen)
                Positioned(
                  left: AppSpacing.md,
                  right: AppSpacing.md,
                  bottom: AppSpacing.sm,
                  child: SafeArea(
                    top: false,
                    child: Center(
                      child: KineticLiquidDock(
                        activeIndex: _activeTabIndex,
                        items: const [
                          KineticDockItem(
                            icon: Icons.shield_outlined,
                            activeIcon: Icons.shield_rounded,
                            label: 'Bóveda',
                          ),
                          KineticDockItem(
                            icon: Icons.key_outlined,
                            activeIcon: Icons.key_rounded,
                            label: 'Generador',
                          ),
                          KineticDockItem(
                            icon: Icons.settings_outlined,
                            activeIcon: Icons.settings_rounded,
                            label: 'Ajustes',
                          ),
                        ],
                        onTap: (index) {
                          if (index == 2) {
                            _openSettingsTab();
                          } else {
                            setState(() => _activeTabIndex = index);
                          }
                        },
                      ),
                    ),
                  ),
                ),
            ],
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
    final defaultOnly = auth.allCategories
        .where((c) => auth.isDefaultCategory(c))
        .toList();

    int countFor(String cat) {
      final lower = cat.trim().toLowerCase();
      return auth.credentials
          .where((c) => (c.categoria ?? '').trim().toLowerCase() == lower)
          .length;
    }

    String countLabel(int count) =>
        '$count ${count == 1 ? 'clave' : 'claves'}';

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
              Text(
                'PERSONALIZADAS (${customOnly.length})',
                style: textTheme.labelSmall,
              ),
              const SizedBox(height: AppSpacing.xs),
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
                      subtitle: Text(
                        countLabel(countFor(cat)),
                        style: textTheme.bodySmall?.copyWith(
                          color: colors.textTertiary,
                          fontSize: 11.5,
                        ),
                      ),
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
              const SizedBox(height: AppSpacing.md),
              const Divider(height: 1),
              const SizedBox(height: AppSpacing.md),
              Text(
                'DEL SISTEMA (${defaultOnly.length})',
                style: textTheme.labelSmall,
              ),
              const SizedBox(height: 2),
              Text(
                'Incluidas por defecto en la bóveda (no se pueden renombrar ni eliminar).',
                style: textTheme.bodySmall?.copyWith(
                  color: colors.textTertiary,
                  fontSize: 11.5,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              ...defaultOnly.map(
                (cat) => Material(
                  color: Colors.transparent,
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      Icons.folder_outlined,
                      color: colors.textSecondary,
                    ),
                    title: Text(cat, style: textTheme.bodyMedium),
                    subtitle: Text(
                      countLabel(countFor(cat)),
                      style: textTheme.bodySmall?.copyWith(
                        color: colors.textTertiary,
                        fontSize: 11.5,
                      ),
                    ),
                    trailing: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: colors.inputSurface,
                        borderRadius: AppRadius.pillAll,
                        border: Border.all(
                          color: colors.inputBorder,
                          width: 1.0,
                        ),
                      ),
                      child: Text(
                        'Sistema',
                        style: textTheme.labelSmall?.copyWith(
                          fontSize: 10.5,
                          letterSpacing: 0.2,
                          color: colors.textSecondary,
                        ),
                      ),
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
  final bool isFirstInGroup;
  final bool isLastInGroup;

  const _CredentialCard({
    required this.cred,
    required this.onTap,
    required this.onLongPress,
    required this.onCopy,
    this.isDeleting = false,
    this.isGridTile = false,
    this.isFirstInGroup = true,
    this.isLastInGroup = true,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;
    final isDark = context.isDarkTheme;
    final hasNotes = cred.notas != null && cred.notas!.trim().isNotEmpty;
    final strength = evaluatePasswordStrength(cred.password);
    final Color strengthColor = switch (strength.label) {
      'Fuerte' => colors.success,
      'Media' => colors.warning,
      'Débil' => colors.danger,
      _ => colors.textTertiary,
    };

    final BorderRadius borderRadius;
    if (isGridTile || (isFirstInGroup && isLastInGroup)) {
      borderRadius = AppRadius.lgAll;
    } else if (isFirstInGroup) {
      borderRadius = const BorderRadius.vertical(
        top: Radius.circular(AppRadius.lg),
      );
    } else if (isLastInGroup) {
      borderRadius = const BorderRadius.vertical(
        bottom: Radius.circular(AppRadius.lg),
      );
    } else {
      borderRadius = BorderRadius.zero;
    }

    final side = BorderSide(color: colors.borderSubtle, width: 1.0);
    final Border cardBorder = isGridTile || (isFirstInGroup && isLastInGroup)
        ? Border.fromBorderSide(side)
        : Border(
            left: side,
            right: side,
            top: isFirstInGroup ? side : BorderSide.none,
            bottom: side,
          );

    final card = Container(
      decoration: BoxDecoration(
        color: colors.surfaceCard,
        borderRadius: borderRadius,
        border: cardBorder,
        boxShadow: isDark ? AppShadows.none : AppShadows.lightCard,
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: borderRadius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: borderRadius,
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
                          if (!isDeleting && cred.password.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            Tooltip(
                              message:
                                  'Contraseña ${strength.label.toLowerCase()}',
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: strengthColor.withValues(
                                    alpha: isDark ? 0.14 : 0.10,
                                  ),
                                  borderRadius: AppRadius.pillAll,
                                  border: Border.all(
                                    color: strengthColor.withValues(
                                      alpha: isDark ? 0.34 : 0.28,
                                    ),
                                    width: 1.0,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Container(
                                      width: 5.5,
                                      height: 5.5,
                                      decoration: BoxDecoration(
                                        color: strengthColor,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      strength.label,
                                      style: textTheme.labelSmall?.copyWith(
                                        fontSize: 10.5,
                                        letterSpacing: 0.1,
                                        fontWeight: FontWeight.w600,
                                        color: strengthColor,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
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

class _KineticSettingsTile extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String title;
  final Color? titleColor;
  final String? subtitle;
  final String? trailingPill;
  final Color? trailingPillColor;
  final bool showChevron;
  final VoidCallback onTap;

  const _KineticSettingsTile({
    required this.icon,
    required this.iconColor,
    required this.title,
    this.titleColor,
    this.subtitle,
    this.trailingPill,
    this.trailingPillColor,
    this.showChevron = true,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;

    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: AppSizes.minTouchTarget),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: colors.inputSurface,
                  borderRadius: AppRadius.smAll,
                  border: Border.all(color: colors.inputBorder, width: 1.0),
                ),
                alignment: Alignment.center,
                child: Icon(icon, size: 18, color: iconColor),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodyLarge?.copyWith(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: titleColor ?? colors.textPrimary,
                      ),
                    ),
                    if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
                      const SizedBox(height: 1),
                      Text(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodySmall?.copyWith(
                          color: colors.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (trailingPill != null) ...[
                const SizedBox(width: AppSpacing.xs),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: colors.inputSurface,
                    borderRadius: AppRadius.pillAll,
                    border: Border.all(color: colors.inputBorder, width: 1.0),
                  ),
                  child: Text(
                    trailingPill!,
                    style: textTheme.labelMedium?.copyWith(
                      fontSize: 11.5,
                      color: trailingPillColor ?? colors.textSecondary,
                    ),
                  ),
                ),
              ],
              if (showChevron) ...[
                const SizedBox(width: AppSpacing.xxs),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: colors.textTertiary,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _VerifyRecoveryKeyDialog extends StatefulWidget {
  const _VerifyRecoveryKeyDialog();

  @override
  State<_VerifyRecoveryKeyDialog> createState() =>
      _VerifyRecoveryKeyDialogState();
}

class _VerifyRecoveryKeyDialogState extends State<_VerifyRecoveryKeyDialog> {
  final _keyController = TextEditingController();
  bool _checking = false;
  bool? _isMatch;
  String? _statusMessage;
  LockboxAlertTone _tone = LockboxAlertTone.info;

  @override
  void dispose() {
    _keyController.dispose();
    super.dispose();
  }

  String get _cleanedHex =>
      _keyController.text.trim().replaceAll(RegExp(r'[\s\-]'), '');

  Future<void> _verify() async {
    setState(() {
      _checking = true;
      _isMatch = null;
      _statusMessage = null;
    });
    try {
      final matches = await context
          .read<AuthController>()
          .verifyRecoveryKey(_keyController.text);
      if (!mounted) return;
      setState(() {
        _isMatch = matches;
        if (matches) {
          _tone = LockboxAlertTone.success;
          _statusMessage =
              '✓ Válida: esta Recovery Key corresponde a tu bóveda actual. Ya puedes guardarla en un lugar seguro.';
        } else {
          _tone = LockboxAlertTone.error;
          _statusMessage =
              '✗ Esta Recovery Key NO corresponde a tu bóveda actual.';
        }
      });
    } on FormatException catch (e) {
      if (!mounted) return;
      setState(() {
        _isMatch = false;
        _tone = LockboxAlertTone.warning;
        _statusMessage = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isMatch = false;
        _tone = LockboxAlertTone.error;
        _statusMessage = mensajeDeError(e, accion: 'verificar la Recovery Key');
      });
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;
    final cleanLen = _cleanedHex.length;

    return AlertDialog(
      scrollable: true,
      title: const Text('Verificar Recovery Key'),
      actionsOverflowAlignment: OverflowBarAlignment.end,
      actionsOverflowButtonSpacing: AppSpacing.xs,
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Pega tu Recovery Key de 64 caracteres para comprobar en local si corresponde a esta bóveda. No modifica tu contraseña ni tus datos.',
              style: textTheme.bodySmall,
            ),
            const SizedBox(height: AppSpacing.sm + 2),
            TextField(
              controller: _keyController,
              maxLines: 2,
              autocorrect: false,
              enabled: !_checking,
              style: context.monoTextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
              ),
              onChanged: (_) => setState(() {
                _isMatch = null;
                _statusMessage = null;
              }),
              onSubmitted: (_) {
                if (!_checking) _verify();
              },
              decoration: InputDecoration(
                labelText: 'Recovery Key (64 hex)',
                alignLabelWithHint: true,
                suffixIcon: _keyController.text.isNotEmpty
                    ? IconButton(
                        tooltip: 'Limpiar clave',
                        icon: const Icon(Icons.close_rounded),
                        onPressed: _checking
                            ? null
                            : () {
                                _keyController.clear();
                                setState(() {
                                  _isMatch = null;
                                  _statusMessage = null;
                                });
                              },
                      )
                    : null,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '$cleanLen / 64 caracteres hex',
              style: textTheme.bodySmall?.copyWith(
                color: cleanLen == 64 ? colors.success : colors.textTertiary,
                fontSize: 11.5,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            if (_statusMessage != null) ...[
              const SizedBox(height: AppSpacing.sm),
              LockboxAlertBanner(
                message: _statusMessage!,
                tone: _tone,
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _checking ? null : () => Navigator.of(context).pop(),
          child: const Text('Cerrar'),
        ),
        FilledButton(
          onPressed: _checking ? null : _verify,
          child: _checking
              ? SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: colors.onCtaPrimary,
                  ),
                )
              : Text(_isMatch == true ? 'Verificar otra' : 'Verificar'),
        ),
      ],
    );
  }
}
