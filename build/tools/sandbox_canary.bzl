"""A test that fails outside the empty chroot of the hermetic sandbox.

Every Bazel module under build/ declares one in its `tools` package, through a
symlink to this file. It needs no shell rules and no C/C++ toolchain, so it
works the same on every Bazel version the modules pin.
"""

def _sandbox_canary_test_impl(ctx):
    executable = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.expand_template(
        template = ctx.file.src,
        output = executable,
        substitutions = {},
        is_executable = True,
    )
    return [DefaultInfo(executable = executable)]

_sandbox_canary_test = rule(
    implementation = _sandbox_canary_test_impl,
    attrs = {
        "src": attr.label(allow_single_file = True, mandatory = True),
    },
    test = True,
)

def sandbox_canary_test(name, src = "sandbox_canary_test.sh", **kwargs):
    """Declares a test that fails when it can see the host.

    The sandbox never mounts /etc/os-release, so the test fails when it can read
    that file. It is tagged `external` and runs every time: a cached pass says
    nothing about the current invocation's sandbox.

    Args:
      name: The test's name.
      src: The canary script.
      **kwargs: Passed to the test rule.
    """
    _sandbox_canary_test(
        name = name,
        src = src,
        tags = ["external"] + kwargs.pop("tags", []),
        **kwargs
    )
