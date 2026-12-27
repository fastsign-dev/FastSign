// Reads certificates and profiles. See include/fs_cert.h. Only uses OpenSSL, zlib and the system's
// liblzma, nothing from zsign.

#include "fs_cert.h"

#include <openssl/bio.h>
#include <openssl/cms.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/pkcs12.h>
#include <openssl/provider.h>
#include <openssl/x509.h>
#include <openssl/x509_vfy.h>
#include <dlfcn.h>
#include <zlib.h>

#include <algorithm>
#include <climits>
#include <cstdlib>
#include <mutex>
#include <string>
#include <vector>
#include <cstring>
#include <cstdio>

namespace {

// Apple Root CA, G2 and G3 (public). Provisioning profiles chain to the first.
const char kAppleRoots[] =
"-----BEGIN CERTIFICATE-----\n"
"MIIEuzCCA6OgAwIBAgIBAjANBgkqhkiG9w0BAQUFADBiMQswCQYDVQQGEwJVUzET\n"
"MBEGA1UEChMKQXBwbGUgSW5jLjEmMCQGA1UECxMdQXBwbGUgQ2VydGlmaWNhdGlv\n"
"biBBdXRob3JpdHkxFjAUBgNVBAMTDUFwcGxlIFJvb3QgQ0EwHhcNMDYwNDI1MjE0\n"
"MDM2WhcNMzUwMjA5MjE0MDM2WjBiMQswCQYDVQQGEwJVUzETMBEGA1UEChMKQXBw\n"
"bGUgSW5jLjEmMCQGA1UECxMdQXBwbGUgQ2VydGlmaWNhdGlvbiBBdXRob3JpdHkx\n"
"FjAUBgNVBAMTDUFwcGxlIFJvb3QgQ0EwggEiMA0GCSqGSIb3DQEBAQUAA4IBDwAw\n"
"ggEKAoIBAQDkkakJH5HbHkdQ6wXtXnmELes2oldMVeyLGYne+Uts9QerIjAC6Bg+\n"
"+FAJ039BqJj50cpmnCRrEdCju+QbKsMflZ56DKRHi1vUFjczy8QPTc4UadHJGXL1\n"
"XQ7Vf1+b8iUDulWPTV0N8WQ1IxVLFVkds5T39pyez1C6wVhQZ48ItCD3y6wsIG9w\n"
"tj8BMIy3Q88PnT3zK0koGsj+zrW5DtleHNbLPbU6rfQPDgCSC7EhFi501TwN22IW\n"
"q6NxkkdTVcGvL0Gz+PvjcM3mo0xFfh9Ma1CWQYnEdGILEINBhzOKgbEwWOxaBDKM\n"
"aLOPHd5lc/9nXmW8Sdh2nzMUZaF3lMktAgMBAAGjggF6MIIBdjAOBgNVHQ8BAf8E\n"
"BAMCAQYwDwYDVR0TAQH/BAUwAwEB/zAdBgNVHQ4EFgQUK9BpR5R2Cf70a40uQKb3\n"
"R01/CF4wHwYDVR0jBBgwFoAUK9BpR5R2Cf70a40uQKb3R01/CF4wggERBgNVHSAE\n"
"ggEIMIIBBDCCAQAGCSqGSIb3Y2QFATCB8jAqBggrBgEFBQcCARYeaHR0cHM6Ly93\n"
"d3cuYXBwbGUuY29tL2FwcGxlY2EvMIHDBggrBgEFBQcCAjCBthqBs1JlbGlhbmNl\n"
"IG9uIHRoaXMgY2VydGlmaWNhdGUgYnkgYW55IHBhcnR5IGFzc3VtZXMgYWNjZXB0\n"
"YW5jZSBvZiB0aGUgdGhlbiBhcHBsaWNhYmxlIHN0YW5kYXJkIHRlcm1zIGFuZCBj\n"
"b25kaXRpb25zIG9mIHVzZSwgY2VydGlmaWNhdGUgcG9saWN5IGFuZCBjZXJ0aWZp\n"
"Y2F0aW9uIHByYWN0aWNlIHN0YXRlbWVudHMuMA0GCSqGSIb3DQEBBQUAA4IBAQBc\n"
"NplMLXi37Yyb3PN3m/J20ncwT8EfhYOFG5k9RzfyqZtAjizUsZAS2L70c5vu0mQP\n"
"y3lPNNiiPvl4/2vIB+x9OYOLUyDTOMSxv5pPCmv/K/xZpwUJfBdAVhEedNO3iyM7\n"
"R6PVbyTi69G3cN8PReEnyvFteO3ntRcXqNx+IjXKJdXZD9Zr1KIkIxH3oayPc4Fg\n"
"xhtbCS+SsvhESPBgOJ4V9T0mZyCKM2r3DYLP3uujL/lTaltkwGMzd/c6ByxW69oP\n"
"IQ7aunMZT7XZNn/Bh1XZp5m5MkL72NVxnn6hUrcbvZNCJBIqxw8dtk2cXmPIS4AX\n"
"UKqK1drk/NAJBzewdXUh\n"
"-----END CERTIFICATE-----\n"
"-----BEGIN CERTIFICATE-----\n"
"MIIFkjCCA3qgAwIBAgIIAeDltYNno+AwDQYJKoZIhvcNAQEMBQAwZzEbMBkGA1UE\n"
"AwwSQXBwbGUgUm9vdCBDQSAtIEcyMSYwJAYDVQQLDB1BcHBsZSBDZXJ0aWZpY2F0\n"
"aW9uIEF1dGhvcml0eTETMBEGA1UECgwKQXBwbGUgSW5jLjELMAkGA1UEBhMCVVMw\n"
"HhcNMTQwNDMwMTgxMDA5WhcNMzkwNDMwMTgxMDA5WjBnMRswGQYDVQQDDBJBcHBs\n"
"ZSBSb290IENBIC0gRzIxJjAkBgNVBAsMHUFwcGxlIENlcnRpZmljYXRpb24gQXV0\n"
"aG9yaXR5MRMwEQYDVQQKDApBcHBsZSBJbmMuMQswCQYDVQQGEwJVUzCCAiIwDQYJ\n"
"KoZIhvcNAQEBBQADggIPADCCAgoCggIBANgREkhI2imKScUcx+xuM23+TfvgHN6s\n"
"XuI2pyT5f1BrTM65MFQn5bPW7SXmMLYFN14UIhHF6Kob0vuy0gmVOKTvKkmMXT5x\n"
"ZgM4+xb1hYjkWpIMBDLyyED7Ul+f9sDx47pFoFDVEovy3d6RhiPw9bZyLgHaC/Yu\n"
"OQhfGaFjQQscp5TBhsRTL3b2CtcM0YM/GlMZ81fVJ3/8E7j4ko380yhDPLVoACVd\n"
"J2LT3VXdRCCQgzWTxb+4Gftr49wIQuavbfqeQMpOhYV4SbHXw8EwOTKrfl+q04tv\n"
"ny0aIWhwZ7Oj8ZhBbZF8+NfbqOdfIRqMM78xdLe40fTgIvS/cjTf94FNcX1RoeKz\n"
"8NMoFnNvzcytN31O661A4T+B/fc9Cj6i8b0xlilZ3MIZgIxbdMYs0xBTJh0UT8TU\n"
"gWY8h2czJxQI6bR3hDRSj4n4aJgXv8O7qhOTH11UL6jHfPsNFL4VPSQ08prcdUFm\n"
"IrQB1guvkJ4M6mL4m1k8COKWNORj3rw31OsMiANDC1CvoDTdUE0V+1ok2Az6DGOe\n"
"HwOx4e7hqkP0ZmUoNwIx7wHHHtHMn23KVDpA287PT0aLSmWaasZobNfMmRtHsHLD\n"
"d4/E92GcdB/O/WuhwpyUgquUoue9G7q5cDmVF8Up8zlYNPXEpMZ7YLlmQ1A/bmH8\n"
"DvmGqmAMQ0uVAgMBAAGjQjBAMB0GA1UdDgQWBBTEmRNsGAPCe8CjoA1/coB6HHcm\n"
"jTAPBgNVHRMBAf8EBTADAQH/MA4GA1UdDwEB/wQEAwIBBjANBgkqhkiG9w0BAQwF\n"
"AAOCAgEAUabz4vS4PZO/Lc4Pu1vhVRROTtHlznldgX/+tvCHM/jvlOV+3Gp5pxy+\n"
"8JS3ptEwnMgNCnWefZKVfhidfsJxaXwU6s+DDuQUQp50DhDNqxq6EWGBeNjxtUVA\n"
"eKuowM77fWM3aPbn+6/Gw0vsHzYmE1SGlHKy6gLti23kDKaQwFd1z4xCfVzmMX3z\n"
"ybKSaUYOiPjjLUKyOKimGY3xn83uamW8GrAlvacp/fQ+onVJv57byfenHmOZ4VxG\n"
"/5IFjPoeIPmGlFYl5bRXOJ3riGQUIUkhOb9iZqmxospvPyFgxYnURTbImHy99v6Z\n"
"SYA7LNKmp4gDBDEZt7Y6YUX6yfIjyGNzv1aJMbDZfGKnexWoiIqrOEDCzBL/FePw\n"
"N983csvMmOa/orz6JopxVtfnJBtIRD6e/J/JzBrsQzwBvDR4yGn1xuZW7AYJNpDr\n"
"FEobXsmII9oDMJELuDY++ee1KG++P+w8j2Ud5cAeh6Squpj9kuNsJnfdBrRkBof0\n"
"Tta6SqoWqPQFZ2aWuuJVecMsXUmPgEkrihLHdoBR37q9ZV0+N0djMenl9MU/S60E\n"
"inpxLK8JQzcPqOMyT/RFtm2XNuyE9QoB6he7hY1Ck3DDUOUUi78/w0EP3SIEIwiK\n"
"um1xRKtzCTrJ+VKACd+66eYWyi4uTLLT3OUEVLLUNIAytbwPF+E=\n"
"-----END CERTIFICATE-----\n"
"-----BEGIN CERTIFICATE-----\n"
"MIICQzCCAcmgAwIBAgIILcX8iNLFS5UwCgYIKoZIzj0EAwMwZzEbMBkGA1UEAwwS\n"
"QXBwbGUgUm9vdCBDQSAtIEczMSYwJAYDVQQLDB1BcHBsZSBDZXJ0aWZpY2F0aW9u\n"
"IEF1dGhvcml0eTETMBEGA1UECgwKQXBwbGUgSW5jLjELMAkGA1UEBhMCVVMwHhcN\n"
"MTQwNDMwMTgxOTA2WhcNMzkwNDMwMTgxOTA2WjBnMRswGQYDVQQDDBJBcHBsZSBS\n"
"b290IENBIC0gRzMxJjAkBgNVBAsMHUFwcGxlIENlcnRpZmljYXRpb24gQXV0aG9y\n"
"aXR5MRMwEQYDVQQKDApBcHBsZSBJbmMuMQswCQYDVQQGEwJVUzB2MBAGByqGSM49\n"
"AgEGBSuBBAAiA2IABJjpLz1AcqTtkyJygRMc3RCV8cWjTnHcFBbZDuWmBSp3ZHtf\n"
"TjjTuxxEtX/1H7YyYl3J6YRbTzBPEVoA/VhYDKX1DyxNB0cTddqXl5dvMVztK517\n"
"IDvYuVTZXpmkOlEKMaNCMEAwHQYDVR0OBBYEFLuw3qFYM4iapIqZ3r6966/ayySr\n"
"MA8GA1UdEwEB/wQFMAMBAf8wDgYDVR0PAQH/BAQDAgEGMAoGCCqGSM49BAMDA2gA\n"
"MGUCMQCD6cHEFl4aXTQY2e3v9GwOAEZLuN+yRhHFD/3meoyhpmvOwgPUnPWTxnS4\n"
"at+qIxUCMG1mihDK1A3UT82NQz60imOlM27jbdoXt2QfyFMm+YhidDkLF1vLUagM\n"
"6BgD56KyKA==\n"
"-----END CERTIFICATE-----\n"
;

void Providers()
{
    static std::once_flag once;
    std::call_once(once, [] {
        // Built into our libcrypto. Certificates exported from Keychain still use RC2-40 and other old stuff.
        OSSL_PROVIDER_load(NULL, "default");
        OSSL_PROVIDER_load(NULL, "legacy");
    });
}

void Reason(char* out, size_t cap, const std::string& s)
{
    if (out && cap) snprintf(out, cap, "%s", s.c_str());
}

std::string OpenSSLError()
{
    unsigned long e = ERR_peek_last_error();
    char buf[256] = { 0 };
    if (e) ERR_error_string_n(e, buf, sizeof(buf));
    ERR_clear_error();
    return buf;
}

bool SetBlob(fs_blob* b, const unsigned char* data, size_t len)
{
    b->data = (unsigned char*)malloc(len ? len : 1);
    if (!b->data) return false;
    if (len) memcpy(b->data, data, len);
    b->len = len;
    return true;
}

bool SetDER(fs_blob* b, X509* x)
{
    unsigned char* der = NULL;
    int len = i2d_X509(x, &der);
    if (len <= 0) return false;
    bool ok = SetBlob(b, der, (size_t)len);
    OPENSSL_free(der);
    return ok;
}

void Hex(const unsigned char* md, unsigned int n, char* out)
{
    for (unsigned int i = 0; i < n; i++) snprintf(out + i * 2, 3, "%02x", md[i]);
}

bool SpkiSha256(X509* x, char out[65])
{
    X509_PUBKEY* pk = X509_get_X509_PUBKEY(x);
    unsigned char* der = NULL;
    int len = pk ? i2d_X509_PUBKEY(pk, &der) : 0;
    if (len <= 0) return false;
    unsigned char md[32];
    unsigned int n = 0;
    bool ok = EVP_Digest(der, (size_t)len, md, &n, EVP_sha256(), NULL) == 1 && n == 32;
    OPENSSL_free(der);
    if (ok) Hex(md, 32, out);
    return ok;
}

X509* DerToX509(const void* der, size_t len)
{
    const unsigned char* p = (const unsigned char*)der;
    X509* x = d2i_X509(NULL, &p, (long)len);
    if (x && p != (const unsigned char*)der + len) { X509_free(x); return NULL; }
    return x;
}

// One DER element: tag, start of value, end of value.
bool Tlv(const unsigned char* d, size_t n, size_t at, unsigned char* tag, size_t* vs, size_t* ve)
{
    if (at + 2 > n) return false;
    *tag = d[at];
    size_t p = at + 1;
    size_t len = d[p++];
    if (len & 0x80) {
        size_t k = len & 0x7f;
        if (k == 0 || k > 4 || p + k > n) return false;
        len = 0;
        for (size_t i = 0; i < k; i++) len = (len << 8) | d[p++];
    }
    if (p + len > n) return false;
    *vs = p;
    *ve = p + len;
    return true;
}

bool IsBase64Text(const unsigned char* d, size_t n, size_t* letters)
{
    size_t c = 0;
    for (size_t i = 0; i < n; i++) {
        unsigned char ch = d[i];
        if ((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '+' || ch == '/' ||
            ch == '=' || ch == '-' || ch == '_') { c++; continue; }
        if (ch == '\r' || ch == '\n' || ch == ' ' || ch == '\t') continue;
        return false;
    }
    *letters = c;
    return c >= 64;
}

std::vector<unsigned char> Base64Decode(const unsigned char* d, size_t n)
{
    std::string s;
    s.reserve(n);
    for (size_t i = 0; i < n; i++) {
        char ch = (char)d[i];
        if (ch == '-') ch = '+';
        else if (ch == '_') ch = '/';
        else if (ch == '\r' || ch == '\n' || ch == ' ' || ch == '\t') continue;
        s.push_back(ch);
    }
    while (s.size() % 4) s.push_back('=');
    std::vector<unsigned char> out(s.size() / 4 * 3 + 3);
    int len = EVP_DecodeBlock(out.data(), (const unsigned char*)s.data(), (int)s.size());
    if (len < 0) return {};
    size_t pad = 0;
    if (!s.empty() && s[s.size() - 1] == '=') pad++;
    if (s.size() > 1 && s[s.size() - 2] == '=') pad++;
    out.resize((size_t)len - pad);
    return out;
}

bool Contains(const unsigned char* d, size_t n, const char* needle)
{
    size_t k = strlen(needle);
    if (k > n) return false;
    for (size_t i = 0; i + k <= n; i++)
        if (memcmp(d + i, needle, k) == 0) return true;
    return false;
}

// Issuer chain for `leaf` out of `pool` (nearest first).
STACK_OF(X509)* ChainFor(X509* leaf, STACK_OF(X509)* pool)
{
    STACK_OF(X509)* chain = sk_X509_new_null();
    X509* cur = leaf;
    for (int depth = 0; pool && depth < 6; depth++) {
        X509* next = NULL;
        for (int i = 0; i < sk_X509_num(pool); i++) {
            X509* c = sk_X509_value(pool, i);
            if (X509_cmp(c, cur) == 0 || X509_cmp(c, leaf) == 0) continue;
            if (X509_check_issued(c, cur) == X509_V_OK) { next = c; break; }
        }
        if (!next) break;
        bool seen = false;
        for (int i = 0; i < sk_X509_num(chain); i++) if (X509_cmp(sk_X509_value(chain, i), next) == 0) seen = true;
        if (seen) break;
        X509_up_ref(next);
        sk_X509_push(chain, next);
        if (X509_check_issued(next, next) == X509_V_OK) break;   // self-signed root
        cur = next;
    }
    return chain;
}

// Fills `out` from an opened key + leaf (+ pool of other certificates). Takes no ownership.
int Finish(EVP_PKEY* pkey, X509* cert, STACK_OF(X509)* pool, const char* exportPass, fs_identity* out, char* reason,
           size_t cap)
{
    if (!pkey || !cert) { Reason(reason, cap, "No private key and certificate pair."); return FS_NO_KEY; }
    if (X509_check_private_key(cert, pkey) != 1) {
        ERR_clear_error();
        Reason(reason, cap, "The private key doesn't belong to the certificate.");
        return FS_KEY_MISMATCH;
    }
    STACK_OF(X509)* chain = ChainFor(cert, pool);
    int rc = FS_OK;
    if (!SetDER(&out->leaf, cert) || !SpkiSha256(cert, out->spki_sha256)) rc = FS_ERROR;
    if (rc == FS_OK && sk_X509_num(chain) > 0 && !SetDER(&out->issuer, sk_X509_value(chain, 0))) rc = FS_ERROR;
    if (rc == FS_OK) {
        // 0, 0 = OpenSSL 3 defaults: PBES2 AES-256-CBC with PBKDF2 for both bags, SHA-256 MAC.
        PKCS12* p12 = PKCS12_create(exportPass ? exportPass : "", NULL, pkey, cert, chain, 0, 0, 0, 0, 0);
        unsigned char* der = NULL;
        int len = p12 ? i2d_PKCS12(p12, &der) : 0;
        if (len <= 0 || !SetBlob(&out->p12, der, (size_t)len)) {
            Reason(reason, cap, "Couldn't re-export the certificate (" + OpenSSLError() + ").");
            rc = FS_ERROR;
        }
        if (der) OPENSSL_free(der);
        PKCS12_free(p12);
    }
    sk_X509_pop_free(chain, X509_free);
    return rc;
}

int OpenP12(const unsigned char* d, size_t n, const char* password, const char* exportPass, fs_identity* out,
            char* reason, size_t cap)
{
    const unsigned char* p = d;
    PKCS12* p12 = d2i_PKCS12(NULL, &p, (long)n);
    if (!p12) { ERR_clear_error(); Reason(reason, cap, "Not a .p12 file."); return FS_NOT_IDENTITY; }
    const char* pass = password ? password : "";
    bool given = pass[0] != 0;
    const char* use = pass;
    if (PKCS12_mac_present(p12)) {
        if (!PKCS12_verify_mac(p12, pass, -1)) {
            if (!given && PKCS12_verify_mac(p12, NULL, 0)) {
                use = NULL;
            } else {
                PKCS12_free(p12);
                ERR_clear_error();
                Reason(reason, cap, given ? "Wrong password." : "Needs a password.");
                return given ? FS_WRONG_PASSWORD : FS_NEEDS_PASSWORD;
            }
        }
    }
    EVP_PKEY* pkey = NULL;
    X509* cert = NULL;
    STACK_OF(X509)* ca = NULL;
    bool macOK = PKCS12_mac_present(p12) == 1;
    if (!PKCS12_parse(p12, use, &pkey, &cert, &ca)) {
        std::string why = OpenSSLError();
        PKCS12_free(p12);
        if (macOK) {
            // The password was right, so there's something in here this build can't decrypt.
            Reason(reason, cap, "Unsupported encryption (" + why + ").");
            return FS_UNSUPPORTED;
        }
        Reason(reason, cap, given ? "Wrong password." : "Needs a password.");
        return given ? FS_WRONG_PASSWORD : FS_NEEDS_PASSWORD;
    }
    PKCS12_free(p12);
    int rc;
    if (!pkey) {
        Reason(reason, cap, "The .p12 has the certificate but not its private key.");
        rc = FS_NO_KEY;
    } else {
        if (!cert && ca) {
            // No localKeyID link: find the certificate that owns the key.
            for (int i = 0; i < sk_X509_num(ca); i++) {
                X509* c = sk_X509_value(ca, i);
                if (X509_check_private_key(c, pkey) == 1) { cert = c; X509_up_ref(cert); break; }
            }
            ERR_clear_error();
        }
        rc = cert ? Finish(pkey, cert, ca, exportPass, out, reason, cap)
                  : (Reason(reason, cap, "The .p12 has a private key but no certificate for it."), FS_KEY_MISMATCH);
    }
    EVP_PKEY_free(pkey);
    X509_free(cert);
    sk_X509_pop_free(ca, X509_free);
    return rc;
}

int PemPassword(char* buf, int size, int, void* u)
{
    const char* pass = (const char*)u;
    int n = (int)strlen(pass);
    if (n >= size) n = size - 1;
    memcpy(buf, pass, (size_t)n);
    return n;
}

int OpenPEM(const unsigned char* d, size_t n, const char* password, const char* exportPass, fs_identity* out,
            char* reason, size_t cap)
{
    const char* pass = password ? password : "";
    STACK_OF(X509)* certs = sk_X509_new_null();
    BIO* bio = BIO_new_mem_buf(d, (int)n);
    for (X509* x; (x = PEM_read_bio_X509(bio, NULL, NULL, NULL)) != NULL;) sk_X509_push(certs, x);
    BIO_free(bio);
    ERR_clear_error();

    bool hasKey = Contains(d, n, "PRIVATE KEY-----");
    EVP_PKEY* pkey = NULL;
    if (hasKey) {
        bio = BIO_new_mem_buf(d, (int)n);
        pkey = PEM_read_bio_PrivateKey(bio, NULL, PemPassword, (void*)pass);
        BIO_free(bio);
        ERR_clear_error();
    }
    int rc;
    if (sk_X509_num(certs) == 0 && !hasKey) {
        Reason(reason, cap, "No certificate in this PEM file.");
        rc = FS_NOT_IDENTITY;
    } else if (!hasKey) {
        Reason(reason, cap, "The certificate is here but not its private key.");
        rc = FS_NO_KEY;
    } else if (!pkey) {
        bool encrypted = Contains(d, n, "ENCRYPTED") || Contains(d, n, "Proc-Type: 4,ENCRYPTED");
        if (encrypted) {
            Reason(reason, cap, pass[0] ? "Wrong password." : "Needs a password.");
            rc = pass[0] ? FS_WRONG_PASSWORD : FS_NEEDS_PASSWORD;
        } else {
            Reason(reason, cap, "The private key can't be read.");
            rc = FS_UNSUPPORTED;
        }
    } else {
        X509* leaf = NULL;
        for (int i = 0; i < sk_X509_num(certs); i++)
            if (X509_check_private_key(sk_X509_value(certs, i), pkey) == 1) { leaf = sk_X509_value(certs, i); break; }
        ERR_clear_error();
        if (!leaf) {
            Reason(reason, cap, sk_X509_num(certs) ? "The private key doesn't belong to the certificate."
                                                   : "A private key without its certificate.");
            rc = sk_X509_num(certs) ? FS_KEY_MISMATCH : FS_NO_KEY;
        } else {
            rc = Finish(pkey, leaf, certs, exportPass, out, reason, cap);
        }
    }
    EVP_PKEY_free(pkey);
    sk_X509_pop_free(certs, X509_free);
    return rc;
}

} // namespace

extern "C" int fs_is_pkcs12(const void* data, size_t len)
{
    const unsigned char* d = (const unsigned char*)data;
    unsigned char tag;
    size_t vs, ve, vs2, ve2, vs3, ve3, vs4, ve4;
    if (!d || len < 32 || !Tlv(d, len, 0, &tag, &vs, &ve) || tag != 0x30) return 0;
    if (!Tlv(d, ve, vs, &tag, &vs2, &ve2) || tag != 0x02 || ve2 - vs2 != 1 || d[vs2] != 3) return 0;
    if (!Tlv(d, ve, ve2, &tag, &vs3, &ve3) || tag != 0x30) return 0;
    if (!Tlv(d, ve3, vs3, &tag, &vs4, &ve4) || tag != 0x06) return 0;
    static const unsigned char pkcs7data[] = { 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07, 0x01 };
    return ve4 - vs4 == sizeof(pkcs7data) && memcmp(d + vs4, pkcs7data, sizeof(pkcs7data)) == 0;
}

extern "C" int fs_is_x509(const void* data, size_t len)
{
    if (!data || len < 64 || ((const unsigned char*)data)[0] != 0x30) return 0;
    X509* x = DerToX509(data, len);
    ERR_clear_error();
    if (!x) return 0;
    X509_free(x);
    return 1;
}

extern "C" int fs_identity_open(const void* data, size_t len, const char* password, const char* export_password,
                                fs_identity* out, char* reason, size_t reason_len)
{
    if (reason && reason_len) reason[0] = 0;
    if (!data || !len || !out) return FS_ERROR;
    memset(out, 0, sizeof(*out));
    Providers();
    const unsigned char* d = (const unsigned char*)data;
    int rc;
    if (fs_is_pkcs12(d, len)) {
        rc = OpenP12(d, len, password, export_password, out, reason, reason_len);
    } else if (Contains(d, len < 4096 ? len : 4096, "-----BEGIN ")) {
        rc = OpenPEM(d, len, password, export_password, out, reason, reason_len);
    } else if (fs_is_x509(d, len)) {
        Reason(reason, reason_len, "A certificate without its private key.");
        rc = FS_NO_KEY;
    } else {
        size_t letters = 0;
        rc = FS_NOT_IDENTITY;
        Reason(reason, reason_len, "Not a certificate.");
        if (len < (2 << 20) && IsBase64Text(d, len, &letters)) {
            std::vector<unsigned char> raw = Base64Decode(d, len);
            if (!raw.empty() && fs_is_pkcs12(raw.data(), raw.size()))
                rc = OpenP12(raw.data(), raw.size(), password, export_password, out, reason, reason_len);
        }
    }
    if (rc != FS_OK) fs_identity_free(out);
    ERR_clear_error();
    return rc;
}

extern "C" void fs_identity_free(fs_identity* id)
{
    if (!id) return;
    if (id->p12.data) OPENSSL_cleanse(id->p12.data, id->p12.len);
    free(id->leaf.data);
    free(id->issuer.data);
    free(id->p12.data);
    memset(id, 0, sizeof(*id));
}

extern "C" int fs_cert_spki_sha256(const void* der, size_t len, char out[65])
{
    if (!der || !len || !out) return FS_ERROR;
    memset(out, 0, 65);
    X509* x = DerToX509(der, len);
    if (!x) { ERR_clear_error(); return FS_ERROR; }
    bool ok = SpkiSha256(x, out);
    X509_free(x);
    return ok ? FS_OK : FS_ERROR;
}

extern "C" int fs_cert_sha1(const void* der, size_t len, char out[41])
{
    if (!der || !len || !out) return FS_ERROR;
    memset(out, 0, 41);
    unsigned char md[20];
    unsigned int n = 0;
    if (EVP_Digest(der, len, md, &n, EVP_sha1(), NULL) != 1 || n != 20) return FS_ERROR;
    Hex(md, 20, out);
    return FS_OK;
}

extern "C" int fs_cms_verify(const void* der, size_t len, const char* extra_root_pem)
{
    if (!der || !len) return 0;
    Providers();
    const unsigned char* p = (const unsigned char*)der;
    CMS_ContentInfo* cms = d2i_CMS_ContentInfo(NULL, &p, (long)len);
    if (!cms) { ERR_clear_error(); return 0; }
    X509_STORE* store = X509_STORE_new();
    auto addPEM = [&](const char* pem) {
        BIO* b = BIO_new_mem_buf(pem, -1);
        for (X509* x; (x = PEM_read_bio_X509(b, NULL, NULL, NULL)) != NULL;) { X509_STORE_add_cert(store, x); X509_free(x); }
        BIO_free(b);
        ERR_clear_error();
    };
    addPEM(kAppleRoots);
    if (extra_root_pem && extra_root_pem[0]) addPEM(extra_root_pem);
    X509_STORE_set_flags(store, X509_V_FLAG_NO_CHECK_TIME);
    X509_STORE_set_purpose(store, X509_PURPOSE_ANY);
    BIO* sink = BIO_new(BIO_s_null());
    int ok = CMS_verify(cms, NULL, store, NULL, sink, CMS_BINARY) == 1;
    BIO_free(sink);
    X509_STORE_free(store);
    CMS_ContentInfo_free(cms);
    ERR_clear_error();
    return ok ? 1 : 0;
}

extern "C" long fs_inflate_raw(const void* in, size_t in_len, void* out, size_t out_len)
{
    z_stream z;
    memset(&z, 0, sizeof(z));
    if (inflateInit2(&z, -MAX_WBITS) != Z_OK) return -1;
    z.next_in = (Bytef*)in;
    z.avail_in = (uInt)in_len;
    z.next_out = (Bytef*)out;
    z.avail_out = (uInt)out_len;
    int r = inflate(&z, Z_FINISH);
    long n = (long)(out_len - z.avail_out);
    inflateEnd(&z);
    if (r != Z_STREAM_END) return -1;
    return n;
}

// iOS has liblzma, but the SDK has no header for it. This is lzma_stream from lzma/base.h, which never changes.
struct LzmaStream {
    const uint8_t* next_in; size_t avail_in; uint64_t total_in;
    uint8_t* next_out; size_t avail_out; uint64_t total_out;
    const void* allocator; void* internal; void* reserved[4];
    uint64_t seek_pos; uint64_t reserved_int[1]; size_t reserved_size[2]; int reserved_enum[2];
};

// Runs `step` until it says it's done, with a buffer that grows up to `max`. `step` returns 1 for more, 0 for done and
// -1 for broken.
template <class Step> static void* unpackAll(size_t in_len, size_t max, size_t* out_len, Step step)
{
    size_t room = std::min(max, std::max((size_t)1 << 16, in_len * 4)), have = 0;
    uint8_t* out = (uint8_t*)malloc(room ? room : 1);
    while (out) {
        size_t wrote = 0;
        const int state = step(out + have, room - have, &wrote);
        have += wrote;
        if (state == 0) { *out_len = have; return out; }
        // Not done, and it had room left: the file ends too early.
        if (state < 0 || have < room || room >= max) break;
        room = std::min(max, room * 2);
        uint8_t* more = (uint8_t*)realloc(out, room);
        if (!more) break;
        out = more;
    }
    free(out);
    return nullptr;
}

extern "C" void* fs_unpack(const void* in, size_t in_len, size_t max, size_t* out_len)
{
    const uint8_t* head = (const uint8_t*)in;
    *out_len = 0;
    if (in_len < 6 || in_len > UINT_MAX) return nullptr;
    if (head[0] == 0x1f && head[1] == 0x8b) {
        z_stream z;
        memset(&z, 0, sizeof(z));
        if (inflateInit2(&z, MAX_WBITS + 16) != Z_OK) return nullptr;
        z.next_in = (Bytef*)in;
        z.avail_in = (uInt)in_len;
        void* out = unpackAll(in_len, max, out_len, [&](uint8_t* to, size_t room, size_t* wrote) {
            const uInt n = (uInt)std::min(room, (size_t)1 << 30);
            z.next_out = to;
            z.avail_out = n;
            const int r = inflate(&z, Z_NO_FLUSH);
            *wrote = n - z.avail_out;
            return r == Z_STREAM_END ? 0 : r == Z_OK || r == Z_BUF_ERROR ? 1 : -1;
        });
        inflateEnd(&z);
        return out;
    }
    const bool xz = !memcmp(head, "\xfd" "7zXZ", 6);
    if (!xz && head[0] != 0x5d) return nullptr;
#ifdef __APPLE__
    void* library = dlopen("/usr/lib/liblzma.5.dylib", RTLD_LAZY);
#else
    void* library = dlopen("liblzma.so.5", RTLD_LAZY);
#endif
    if (!library) return nullptr;
    auto start = (int (*)(LzmaStream*, uint64_t, uint32_t))dlsym(library, "lzma_auto_decoder");
    auto code = (int (*)(LzmaStream*, int))dlsym(library, "lzma_code");
    auto end = (void (*)(LzmaStream*))dlsym(library, "lzma_end");
    if (!start || !code || !end) return nullptr;
    LzmaStream z;
    memset(&z, 0, sizeof(z));
    if (start(&z, 256ull << 20, 0) != 0) return nullptr;
    z.next_in = head;
    z.avail_in = in_len;
    void* out = unpackAll(in_len, max, out_len, [&](uint8_t* to, size_t room, size_t* wrote) {
        z.next_out = to;
        z.avail_out = room;
        const int r = code(&z, 3 /* LZMA_FINISH */);
        *wrote = room - z.avail_out;
        return r == 1 /* LZMA_STREAM_END */ ? 0 : r == 0 ? 1 : -1;
    });
    end(&z);
    return out;
}

extern "C" uint32_t fs_crc32(const void* data, size_t len)
{
    return (uint32_t)crc32(0L, (const Bytef*)data, (uInt)len);
}

extern "C" long fs_aes128gcm_open(const unsigned char key[16], const void* sealed, size_t len, void* out)
{
    if (!key || !sealed || len < 12 + 16 || !out) return -1;
    const unsigned char* s = (const unsigned char*)sealed;
    size_t ctLen = len - 12 - 16;
    EVP_CIPHER_CTX* ctx = EVP_CIPHER_CTX_new();
    int n = 0, f = 0;
    long rc = -1;
    if (ctx && EVP_DecryptInit_ex(ctx, EVP_aes_128_gcm(), NULL, NULL, NULL) == 1 &&
        EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_IVLEN, 12, NULL) == 1 &&
        EVP_DecryptInit_ex(ctx, NULL, NULL, key, s) == 1 &&
        EVP_DecryptUpdate(ctx, (unsigned char*)out, &n, s + 12, (int)ctLen) == 1 &&
        EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_TAG, 16, (void*)(s + 12 + ctLen)) == 1 &&
        EVP_DecryptFinal_ex(ctx, (unsigned char*)out + n, &f) == 1) {
        rc = n + f;
    }
    EVP_CIPHER_CTX_free(ctx);
    ERR_clear_error();
    return rc;
}
