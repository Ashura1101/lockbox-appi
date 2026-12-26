# Security Audit Report - Lockbox Password Manager

**Date:** October 18, 2026  
**Last documentation update:** November 1, 2026 (DIS-01 corrections)  
**Auditor:** Security Analysis (Automated Code Review)  
**Scope:** Full codebase analysis across all three platforms  

> **Nota de actualización (DIS-01):** este informe se corrigió para eliminar la afirmación de arquitectura Zero-Knowledge. Lockbox usa cifrado en reposo del lado del servidor: los clientes envían la contraseña maestra por HTTPS, la API la verifica con bcrypt, deriva la clave Fernet en el servidor (PBKDF2-HMAC-SHA256, 600 000 iteraciones) y cifra/descifra allí; las contraseñas descifradas se devuelven al cliente. No hay cifrado de extremo a extremo ni conocimiento cero implementado.

---

## Executive Summary

Lockbox Password Manager uses server-side encryption at rest, not a Zero-Knowledge architecture. The clients send the master password over HTTPS; the API verifies its bcrypt hash, derives the Fernet key on the server (PBKDF2-HMAC-SHA256, 600,000 iterations), and returns decrypted passwords to the client. The cryptographic primitives are sound, but this trust model places the master password and decrypted secrets in the API process during each request. Critical issues include lack of 2FA support, plaintext credentials in the local `.env` file (not tracked by Git), insufficient memory protection, and missing platform security controls on Android.

---

## 1. Implemented Security Measures

### 1.1 Cryptography

| Measure | Implementation | Platform | File Reference |
|---------|----------------|----------|----------------|
| KDF Algorithm | PBKDF2-HMAC-SHA256 | Backend (server-side) | `seguridad.py:90-95` |
| KDF Iterations | 600,000 iterations | Backend (server-side) | `seguridad.py:94` |
| Password Hashing | bcrypt (rounds=12) | Backend + mobile local unlock | `seguridad.py:43` |
| Encryption | Fernet (AES-128-CBC + HMAC-SHA256) | Backend (server-side) | `seguridad.py:10,115` |
| Salt Length | 16 bytes (128-bit) | Backend (server-side) | `seguridad.py:74` |
| CSPRNG | `secrets` module / `os.urandom()` | All | `seguridad.py:74,160` |
| Token Algorithm | JWT HS256 | Backend | `seguridad.py:25` |
| Session Tokens | Access (15 min) + Refresh (7 days) | Backend | `seguridad.py:248-257` |

### 1.2 Authentication & Session Management

| Measure | Implementation | Platform | File Reference |
|---------|----------------|----------|----------------|
| Rate Limiting | Flask-Limiter (5 login/min) | Backend | `app_api.py:150-156,367` |
| Login Rate Limit | 5 attempts/minute | Backend | `app_api.py:367` |
| Registration Rate Limit | 3 registrations/minute | Backend | `app_api.py:324` |
| Token Rotation | Refresh tokens rotate on use | Backend | `app_api.py:293-301` |
| Token Revocation | JTI blacklist in database | Backend | `app_db.py:226-244` |
| Credential Validation | Min 8 characters for master | Backend | `app_api.py:337-338` |
| Domain Normalization | Normalizes site/domain input for storage and search; does not protect login forms | Backend + Desktop | `seguridad.py:205-237` |

### 1.3 Storage Security

| Measure | Implementation | Platform | File Reference |
|---------|----------------|----------|----------------|
| Master Hash Storage | bcrypt hashed | Database | `app_db.py:96-100` |
| Encryption Salt | 16 bytes binary | Database | `app_db.py:102-105` |
| Password Encryption | Fernet tokens (binary) | Database | `app_db.py:186-189` |
| Session Storage | Chrome session storage (volatile) | Extension | `popup.js:242-246` |
| Token Storage | Session storage (memory only) | Extension | `popup.js:242-246` |
| Secure Storage | flutter_secure_storage | Mobile | `pubspec.yaml:17` |

### 1.4 Network Security

| Measure | Implementation | Platform | File Reference |
|---------|----------------|----------|----------------|
| CORS Policy | Explicit whitelist | Backend | `app_api.py:95-136` |
| CSP Header | `default-src 'none'` | Backend | `app_api.py:170` |
| Security Headers | X-Content-Type-Options, X-Frame-Options | Backend | `app_api.py:166-169` |
| Token Auth | Bearer JWT in Authorization header | Backend | `app_api.py:209-216` |
| HTTPS Usage | API URL uses HTTPS (no HSTS or certificate pinning) | Extension | `popup.js:1` |

CORS is enforced by browsers only; it does not authenticate or block non-browser clients. See `THREAT_MODEL.md` §6.

### 1.5 Data Protection

| Measure | Implementation | Platform | File Reference |
|---------|----------------|----------|----------------|
| Duplicate Detection | HMAC-SHA256 password hash | Backend | `seguridad.py:138-146` |
| Recovery Key | Generated at registration | Backend | `app_api.py:349-350` |
| Error Handling | Login: generic message for invalid credentials; `update_credential` and `delete_credential`: return `str(e)` details in 500 responses | Backend | `app_api.py:383,649-650,747-748` |
| Input Validation | Manual validation in Flask endpoints; Pydantic only in legacy `api.py` | Backend | `app_api.py`, `api.py:70-73` |

### 1.6 Extension Security

| Measure | Implementation | Platform | File Reference |
|---------|----------------|----------|----------------|
| Manifest Version | Manifest V3 | Extension | `manifest.json:2` |
| Clipboard Auto-Clear | Attempted after 30 seconds; depends on `navigator.clipboard.readText()` and no `clipboardRead` permission is declared | Extension | `popup.js:409-425` |
| Autofill Injection | Scripting API | Extension | `popup.js:738-763` |

### 1.7 Mobile Security

| Measure | Implementation | Platform | File Reference |
|---------|----------------|----------|----------------|
| Biometric Auth | local_auth package | Mobile | `pubspec.yaml:20` |
| Secure Storage | Keychain/Keystore integration | Mobile | `pubspec.yaml:17` |
| Local Database | sqflite; **no encryption** (`lockbox_offline.db` stores passwords in plaintext) | Mobile | `local_database_service.dart:12,35`, `vault_repository.dart:104` |

> **Corrección DIS-01:** la base local del móvil no está cifrada; almacena el valor que la API devuelve en el campo `password`. Esto corrige la versión anterior de este informe y coincide con `THREAT_MODEL.md` (T-09).

---

## 2. Missing Security Measures & Gaps

### 2.1 Critical Findings

| Severity | Finding | Platform | Effort | File Reference |
|----------|---------|----------|--------|----------------|
| CRITICAL | Plaintext credentials in local `.env` file (not tracked by Git) | All | Low | `.env:6` |
| CRITICAL | No 2FA/TOTP support | All | Medium | Not implemented |
| CRITICAL | No Argon2id for password hashing | All | Medium | Only bcrypt used |
| HIGH | No account lockout after failed attempts | All | Low | `app_api.py:367-398` |
| HIGH | Master password in extension session storage | Extension | Low | `popup.js:248` |
| HIGH | No memory protection/secrets clearing | All | High | Not implemented |
| HIGH | JWT secret stored in local `.env` (not tracked by Git) | Backend | Low | `.env:9` |
| MEDIUM | No biometric prompt confirmation on Android | Mobile | Low | Not analyzed |
| MEDIUM | Missing certificate pinning for API | Extension | Medium | Not implemented |
| MEDIUM | No audit logging of security events | Backend | Medium | Not implemented |

### 2.2 Detailed Critical Findings

#### CRITICAL: Plaintext Database Password in Local `.env`

**Evidence:** `.env:6` (value redacted in this revision)
```
DB_PASSWORD=<redacted>
```

**Risk:** Anyone with access to the local file or the deployment environment can obtain the database credentials. This compromises the entire PostgreSQL database containing user data and encrypted password vaults. `.env` is listed in `.gitignore` and is not tracked by Git, so this is a local/deployment exposure rather than a repository exposure.

**Recommendation:** Rotate the exposed database password and remove it from the local `.env`; use environment variables set by the deployment platform (Render, Docker secrets, Kubernetes secrets) or database connection pooling services. Keep `.env` out of Git (it is already listed in `.gitignore`).

#### CRITICAL: JWT Secret Stored in Local `.env`

**Evidence:** `.env:9` (value redacted in this revision)
```
JWT_SECRET_KEY="<redacted>"
```

**Risk:** This secret allows attackers to forge JWT tokens, impersonate any user, and access all password vaults without knowing master passwords. `.env` is listed in `.gitignore` and is not tracked by Git, so this is a local/deployment exposure rather than a repository exposure.

**Recommendation:** Rotate this key immediately. Store it in platform-managed secrets (Render Environment Variables, not in `.env`). Keep `.env` out of Git (already in `.gitignore`) and implement token verification with key rotation.

#### CRITICAL: No Two-Factor Authentication (2FA)

**Evidence:** Code analysis shows no TOTP/WebAuthn implementation anywhere in the codebase.

**Risk:** Master password compromise leads to complete account takeover. No additional barrier exists for attackers who obtain or guess the master password.

**Recommendation:** Implement TOTP (Time-based One-Time Password) using a library like `pyotp` for backend and platform-appropriate APIs for mobile. Add WebAuthn support for passwordless authentication.

#### HIGH: Master Password Stored in Extension Session Storage

**Evidence:** `popup.js:212-215, 248`
```javascript
chrome.storage.session.get(["currentUser", "masterPassword"], (data) => {
  if (data.currentUser && data.masterPassword) {
    showMainView(data.currentUser);
  }
```

**Risk:** While `chrome.storage.session` is volatile (cleared when browser closes), the master password remains in memory during the session. Extensions are vulnerable to XSS attacks that could extract this value from storage.

**Recommendation:** Re-derive the encryption key from a salted hash stored in session storage, requiring the user to enter their password periodically. Never store the plaintext master password.

#### HIGH: No Memory Protection / Secrets Clearing

**Evidence:** No evidence of memory sanitization anywhere in the codebase.

**Risk:** Passwords and encryption keys remain in process memory until garbage collection. Memory dump attacks or malware can extract secrets from memory.

**Recommendation:** Use libraries like `mimalloc` for memory management, implement explicit zeroing of sensitive buffers using `ctypes.memset`, and consider platforms like Tauri that offer better process isolation.

#### HIGH: No Account Lockout or Progressive Delay

**Evidence:** `app_api.py:367-398`
```python
@app.route("/api/login", methods=["POST"])
@limiter.limit("5 per minute")  # Only rate limiting, no account lockout
def login():
```

**Risk:** While rate limiting exists, there's no account lockout or progressive delays. An attacker with a botnet could attempt thousands of master password combinations per day.

**Recommendation:** Implement progressive delays (exponential backoff), account lockout after N failed attempts, and notification to users of suspicious login activity.

---

## 3. Platform Comparison

| Security Measure | Extension | Desktop | Mobile | Backend |
|------------------|-----------|---------|--------|---------|
| Encryption at rest | None locally; server uses Fernet (AES-128-CBC + HMAC-SHA256) | None locally; server uses Fernet | None locally; server uses Fernet; local SQLite is plaintext | Fernet (AES-128-CBC + HMAC-SHA256) on DB fields; key derived server-side |
| Key Derivation | Not used (`deriveKeys` has no callers); server uses PBKDF2-SHA256 (600K) | Server: PBKDF2-SHA256 (600K) | bcrypt local for unlock; server: PBKDF2-SHA256 (600K) | PBKDF2-HMAC-SHA256 (600K) server-side; derived key held in server memory during the request |
| Password Hashing | Server: bcrypt (r12) | Server: bcrypt (r12) | bcrypt local + server: bcrypt (r12) | bcrypt (r12) |
| Biometric Auth | N/A | No | Yes (UI gate only; does not protect keys) | N/A |
| 2FA Support | No | No | No | No |
| Secure Storage | `chrome.storage.session` (includes plaintext `masterPassword`) | Process memory (master password and decrypted cache) | Keychain/Keystore (tokens and plaintext master password); local SQLite unencrypted | N/A |
| Auto-lock | No | No | Yes (5 failed attempts + lifecycle; `auth_controller.dart`) | Token expiry only |
| Root/Jailbreak Detection | N/A | N/A | No | N/A |
| Backup Protection | N/A | N/A | Android: `allowBackup=false` (commit `ebc0598`); iOS not verified | N/A |
| Certificate Pinning | No | N/A | No | N/A |
| CSP Enforcement | Default MV3 (no custom CSP) | N/A | N/A | Yes (API header) |

The Backend column is not N/A for encryption or key derivation: `app_api.py` derives the Fernet key from the master password and the user salt on each request, then encrypts or decrypts in server memory (`seguridad.py:77-135`). The derived key is not persisted.

### Platform-Specific Gaps

**Extension:**
- No `content_security_policy` in manifest (`manifest.json` lacks CSP field)
- Master password persisted in session storage
- No domain validation before autofill
- No isolated world for crypto operations

**Desktop:**
- PyInstaller executable without code signing
- No application-level lock/timeout
- No protection against memory dumps
- No auto-clear of sensitive data on minimize

**Mobile:**
- Android: `allowBackup=false` (commit `ebc0598`); iOS backup protection not verified
- No FLAG_SECURE for sensitive screens
- No root/jailbreak detection
- Biometric confirmation not enforced

**Backend:**
- Debug mode potentially enabled via environment variable
- No request signing for sensitive operations
- Missing security headers (HSTS, Referrer-Policy)
- No IP anomaly detection

---

## 4. Recommendations (Priority Order)

### Immediate Actions (Critical)

1. **Rotate all exposed secrets immediately** - JWT secret and database credentials are present in the local `.env` (not tracked by Git)
2. **Keep `.env` out of version control** - It is already in `.gitignore`; rotate all exposed credentials and remove them from local/deployment copies
3. **Implement 2FA/TOTP** - Add as optional first, then mandatory
4. **Stop storing master password in extension** - Use derived key, require periodic re-entry

### Short-Term (High Priority)

5. **Implement account lockout** - Progressive delays + lockout after failed attempts
6. **Add Argon2id support** - As an option for users wanting stronger password hashing
7. **Implement memory protection** - Zero out buffers containing secrets
8. **Add audit logging** - Log all authentication attempts and sensitive operations
9. **Enable secure database connection** - Use SSL/TLS for PostgreSQL connections
10. **Remove hardcoded fallback credentials** - Remove any default passwords from code

### Medium-Term (Medium Priority)

11. **Implement certificate pinning** - For extension-to-backend communication
12. **Add WebAuthn/Passkey support** - Modern 2FA without SMS vulnerabilities
13. **Implement device fingerprinting** - Detect suspicious login locations
14. **Add breach notification** - Notify users of unusual activity
15. **Secure mobile backups** - Android already uses `allowBackup=false`; verify iOS backup protection and consider encrypted backups

### Long-Term (Best Practices)

16. **Harden the desktop stack** - The desktop is Python/CustomTkinter, not Electron; evaluate a native or hardened runtime with stronger process isolation as a separate architectural change
17. **Implement zero-knowledge sync** - End-to-end encrypted sync between devices (not implemented today; the server currently decrypts)
18. **Add security training mode** - Educate users about phishing
19. **Implement hardware key support** - YubiKey integration for highest security
20. **Achieve security certifications** - SOC 2, ISO 27001 consideration

---

## 5. Dependencies Security Assessment

### Python Dependencies (requirements.txt)

| Package | Version | Known Vulnerabilities | Status |
|---------|---------|----------------------|--------|
| Flask | 3.0.3 | None critical | OK |
| Flask-CORS | 4.0.1 | None critical | OK |
| Flask-Limiter | 3.8.0 | None critical | OK |
| PyJWT | 2.9.0 | CVE-2022-29217 (low) | Update recommended |
| psycopg2-binary | 2.9.9 | None critical | OK |
| SQLAlchemy | 2.0.32 | None critical | OK |
| gunicorn | 22.0.0 | None critical | OK |
| cryptography | 43.0.0 | None critical | OK |
| bcrypt | 4.2.0 | None critical | OK |
| python-dotenv | 1.0.1 | None critical | OK |

### Flutter Dependencies (pubspec.yaml)

| Package | Version | Known Vulnerabilities | Status |
|---------|---------|----------------------|--------|
| http | 1.2.1 | None critical | OK |
| flutter_secure_storage | 10.3.4 | None critical | OK |
| local_auth | 2.2.0 | None critical | OK |
| provider | 6.1.2 | None critical | OK |
| sqflite | 2.4.1 | None critical | OK |
| bcrypt | 1.1.3 | None critical | OK |

`pubspec.lock` is versioned in Git and pins exact versions of direct and transitive dependencies, with `sha256` hashes per package. `pubspec.yaml` uses caret ranges (`^`), so `flutter pub upgrade` can update within the allowed range; reproducibility depends on the committed lockfile. No CI or automated dependency scanning was observed.

### Recommended Updates

- **PyJWT**: Update to 2.10.0+ to address CVE-2022-29217

---

## 6. Conclusion

Lockbox Password Manager uses server-side encryption at rest, not a Zero-Knowledge architecture. The API receives the master password over HTTPS, derives the Fernet key on the server, and returns decrypted passwords to the client; the server is therefore trusted with plaintext secrets during a session. The cryptographic implementations (PBKDF2, bcrypt, Fernet) follow current best practices, but the trust model and several gaps (exposed local secrets, lack of MFA, plaintext mobile SQLite, unused client-side crypto) undermine the overall security posture.

The most immediate actions should focus on:
1. **Secret rotation and secure storage**
2. **Removing the master password from extension storage**
3. **Implementing multi-factor authentication**

The platform-specific implementations are inconsistent: the mobile app has biometrics and secure storage for tokens and the master password but stores vault data in plaintext SQLite; the browser extension has the weakest isolation model and keeps the master password in session storage. A unified security strategy across all platforms is recommended.

The risk level is **HIGH** due to the combination of critical findings (exposed credentials, missing 2FA, memory exposure) that could lead to complete compromise of user password vaults. Remediation of critical findings should be prioritized immediately, followed by high-priority improvements within 30 days.