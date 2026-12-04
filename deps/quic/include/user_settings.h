#pragma once
/* Configuration shared by the guest wolfSSL objects and ngtcp2 TLS adapter. */
#include <stdint.h>
#define SINGLE_THREADED
#define WC_NO_ASYNC_THREADING
#define WOLFSSL_USER_IO
#define WOLFSSL_NO_SOCK
#define NO_FILESYSTEM
#define NO_WRITEV
#define NO_DEV_RANDOM
#define NO_MAIN_DRIVER
#define NO_ERROR_STRINGS
#define NO_WOLFSSL_DIR
#define USER_TIME
#define XTIME quic_time
int quic_seed(unsigned char*, unsigned int);
#define CUSTOM_RAND_GENERATE_SEED quic_seed
#define WOLFSSL_TLS13
#define WOLFSSL_QUIC
#define HAVE_EX_DATA
#define HAVE_TLS_EXTENSIONS
#define HAVE_SUPPORTED_CURVES
#define WOLFSSL_HOSTNAME_VERIFY_ALT_NAME_ONLY
#define WOLFSSL_ALWAYS_VERIFY_CB
/* A CDN may append a cross-signed root above the configured trust anchor. */
#define WOLFSSL_ALT_CERT_CHAINS
#define HAVE_SNI
#define HAVE_ALPN
#define HAVE_HKDF
#define HAVE_ECC
#define HAVE_CURVE25519
#define WOLFSSL_HAVE_MLKEM
#define WOLFSSL_PQC_HYBRIDS
#define WOLFSSL_TLS_NO_MLKEM_STANDALONE
#define WOLFSSL_NO_ML_KEM_512
#define WOLFSSL_NO_ML_KEM_1024
#define WOLFSSL_SHA3
#define WOLFSSL_SHAKE128
#define WOLFSSL_SHAKE256
#define HAVE_ED25519
#define NO_ED25519_SIGN
#define NO_ED25519_MAKE_KEY
#define ECC_TIMING_RESISTANT
/* Both Garden cell targets require Armv8 AES, PMULL and SHA2. Use the
 * upstream Arm routines in the same freestanding C build as the TLS code. */
#define WOLFSSL_ARMASM
#define WOLFSSL_ARMASM_INLINE
/* Web cells target Armv8.0. Keep ML-KEM on the baseline NEON path when
 * the target does not provide the Armv8.1 rounding multiply instructions. */
#ifndef __ARM_FEATURE_QRDMX
    #define WOLFSSL_AARCH64_NO_SQRDMLSH
#endif
#define HAVE_AESGCM
#define WOLFSSL_AES_COUNTER
#define WOLFSSL_AES_DIRECT
#define HAVE_AES_ECB
#define HAVE_CHACHA
#define HAVE_POLY1305
#define WOLFSSL_SHA384
#define WOLFSSL_SHA512
#define WOLFSSL_SP_MATH_ALL
#define NO_RSA
#define NO_DH
#define NO_DSA
#define NO_RC4
#define NO_MD4
#define NO_DES3
#define NO_PSK
#define NO_OLD_TLS
#define NO_SESSION_CACHE
#define WOLFSSL_NO_TLS12
#define OPENSSL_EXTRA
#define WOLFSSL_NO_SOCKADDR_UN
#define NO_WOLFSSL_STUB
struct tm;
struct tm* gmtime_r(const long*, struct tm*);
#define AF_INET  2
#define AF_INET6 10
int inet_pton(int, const char*, void*);
#define HAVE_SESSION_TICKET
#define WOLFSSL_NO_DEF_TICKET_ENC_CB
#define USER_TICKS
#define NO_ERROR_QUEUE
#define NO_PWDBASED
#define NO_WOLFSSL_SERVER
