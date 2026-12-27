// Reads certificates and profiles. Signing is in zsign_api.h. Safe to call from any thread. Never logs or returns a
// password.

#ifndef FASTSIGN_FS_CERT_H
#define FASTSIGN_FS_CERT_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    FS_OK = 0,
    FS_NOT_IDENTITY = 1,     // not a p12, PEM or base64 p12
    FS_NEEDS_PASSWORD = 2,   // locked and the empty password didn't open it
    FS_WRONG_PASSWORD = 3,   // the given password didn't open it
    FS_NO_KEY = 4,           // a certificate without its private key (.cer, or a p12 exported without the key)
    FS_KEY_MISMATCH = 5,     // the private key doesn't belong to the certificate
    FS_UNSUPPORTED = 6,      // password fine, but an encryption this build can't read
    FS_ERROR = 7,
};

typedef struct fs_blob {
    unsigned char *data;
    size_t len;
} fs_blob;

typedef struct fs_identity {
    fs_blob leaf;            // DER of the certificate that owns the private key
    fs_blob issuer;          // DER of its issuer when the file carries it, else empty
    fs_blob p12;             // re-exported PKCS#12 (OpenSSL 3 defaults: AES-256-CBC, PBKDF2, SHA-256 MAC)
    char spki_sha256[65];    // hex SHA-256 of the leaf's SubjectPublicKeyInfo
} fs_identity;

/// Opens a .p12 (DER or base64) or a PEM file with the key and certificate in it. No password means "". `out->p12` gets
/// locked with export_password.
int fs_identity_open(const void *data, size_t len, const char *password, const char *export_password,
                     fs_identity *out, char *reason, size_t reason_len);
void fs_identity_free(fs_identity *id);

/// 1 when the bytes are a DER PKCS#12 (version 3, pkcs7-data auth safe).
int fs_is_pkcs12(const void *data, size_t len);
/// 1 when the bytes are a DER X.509 certificate.
int fs_is_x509(const void *data, size_t len);

/// Hex SHA-256 of a DER certificate's SubjectPublicKeyInfo. FS_OK or FS_ERROR.
int fs_cert_spki_sha256(const void *der, size_t len, char out[65]);
/// Hex SHA-1 of a DER certificate (its usual fingerprint). FS_OK or FS_ERROR.
int fs_cert_sha1(const void *der, size_t len, char out[41]);

/// Checks that Apple signed this .mobileprovision. `extra_root_pem` is for tests. Doesn't look at the dates. 1 if it's
/// real, 0 if not.
int fs_cms_verify(const void *der, size_t len, const char *extra_root_pem);

/// Raw DEFLATE (zip method 8) into exactly out_len bytes. Returns bytes written, or -1.
long fs_inflate_raw(const void *in, size_t in_len, void *out, size_t out_len);
uint32_t fs_crc32(const void *data, size_t len);
/// Unpacks a whole .gz, .xz or .lzma, the kinds a .deb has inside. NULL if it's broken, another kind, or more than `max`
/// bytes. Free with zs_free.
void *fs_unpack(const void *in, size_t in_len, size_t max, size_t *out_len);

/// Decrypts `iv(12) || ciphertext || tag(16)` with AES-128-GCM. out needs len - 28 bytes. Returns how many it wrote, or
/// -1.
long fs_aes128gcm_open(const unsigned char key[16], const void *sealed, size_t len, void *out);

#ifdef __cplusplus
}
#endif

#endif
