load("@rules_cc//cc:cc_library.bzl", "cc_library")

# Darwin configuration for the static OpenSSL backend. crypto.c, bcrypt_pbkdf.c
# and agent.c include their platform implementations as source fragments.
cc_library(
    name = "libssh2",
    srcs = glob(["src/*.c"], exclude = [
        "src/agent_win.c",
        "src/blowfish.c",
        "src/libgcrypt.c",
        "src/mbedtls.c",
        "src/openssl.c",
        "src/os400qc3.c",
        "src/wincng.c",
    ]) + glob(["src/*.h"]),
    textual_hdrs = [
        "src/agent_win.c",
        "src/blowfish.c",
        "src/openssl.c",
    ],
    hdrs = glob(["include/*.h"]),
    includes = ["include"],
    local_defines = [
        "LIBSSH2_OPENSSL",
        "HAVE_UNISTD_H", "HAVE_INTTYPES_H", "HAVE_SYS_SELECT_H",
        "HAVE_SYS_UIO_H", "HAVE_SYS_SOCKET_H", "HAVE_SYS_IOCTL_H",
        "HAVE_SYS_TIME_H", "HAVE_SYS_UN_H", "HAVE_GETTIMEOFDAY",
        "HAVE_STRTOLL", "HAVE_SNPRINTF", "HAVE_MEMSET_S", "HAVE_POLL",
        "HAVE_SELECT", "HAVE_O_NONBLOCK",
    ],
    copts = ["-fvisibility=hidden"],
    deps = ["@//third-party/boringssl:crypto"],
    visibility = ["//visibility:public"],
)
