load("@rules_cc//cc:cc_binary.bzl", "cc_binary")
load("@rules_cc//cc:objc_library.bzl", "objc_library")

objc_library(
    name = "SSHProxy",
    module_name = "SSHProxy",
    enable_modules = True,
    hdrs = glob(["PublicHeaders/**/*.h"]),
    srcs = glob(["Sources/*.m"]),
    includes = ["PublicHeaders"],
    sdk_frameworks = ["Foundation"],
    deps = [
        "//submodules/MtProtoKit",
        "@libssh2//:libssh2",
    ],
    visibility = ["//visibility:public"],
)

objc_library(
    name = "LiveProbeMain",
    testonly = True,
    srcs = ["Tests/LiveProbe.m"],
    deps = [":SSHProxy", "//submodules/OpenSSLEncryptionProvider"],
)

cc_binary(
    name = "LiveProbe",
    testonly = True,
    tags = ["manual"],
    deps = [":LiveProbeMain"],
)
