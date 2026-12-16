# Bazel rules for running docker-compose tests

This bazel ruleset provides a macro so you can run docker-compose tests as bazel test rules. See the [examples](./examples) directory for full usage of the `docker_compose_test` rule.

## Bringing the rule into your Bazel repository

Check the [latest release](https://github.com/salesforce/rules_docker_compose_test/releases) for instructions.

## How does it work?

The rule brings up the docker-compose file(s) and validates that the exit code of the test container is `0`.

## Constraints

This rule only provides a pass/fail result . It doesn't gather coverage information.

## Running tests concurrently

All three macros (`docker_compose_test`, `go_docker_compose_test`,
`junit_docker_compose_test`) are exclusive by default. Set `exclusive = False`
to give each test an isolated Compose project so multiple tests can run at the
same time without sharing containers, networks, or volumes:

```starlark
junit_docker_compose_test(
    name = "integration-test",
    docker_compose_files = [":docker-compose.yml"],
    docker_compose_test_container = "test_container",
    exclusive = False,
    test_image_base = "@openjdk",
)
```

The pre-Compose script can use `DOCKER_COMPOSE_PROJECT_NAME` and append Compose
variables to `DOCKER_COMPOSE_ENV_FILE`. To bound concurrency, add a Bazel named
resource tag and configure its capacity:

```starlark
tags = ["resources:docker_compose:1"]
```

```text
test --local_resources=docker_compose=4
```

See [examples/non-exclusive-test](examples/non-exclusive-test) for a runnable
example.

## Pre-requisites

You need to have a supported version of `docker` installed for the rule to work. Your version should support `-f` and `wait`. You can check if these options are present by running `docker-compose help`.

*If the compose test fails with the following error: `unknown shorthand flag: 'f' in -f`, there is a [known issue](https://github.com/docker/for-mac/issues/6876) with compose installed through docker-desktop. Try running `brew install docker-compose`.

## Example Usage

### Externally Built Image

In this example, the `docker_compose_test` does not actually depend on an image built in the repository. The exit code from the `entrypoint` of `test_container` is used to determine pass/fail.

```starlark
docker_compose_test(
    name = "junit-image-test",
    docker_compose_files = [":docker-compose.yml"],
    docker_compose_test_container = "test_container",
)
```

```yaml
services:
  test_container:
    image: ubuntu:25.04
    entrypoint: ["echo", "Hello World!"]
```

### Locally Built Image

In this example, `rules_oci` is used to build and tag an image (`locally-built-image:1`). The `docker_compose_test` depends on this image.

```starlark
load("@rules_shell//shell:sh_binary.bzl", "sh_binary")

...

oci_load(
    name = "tarball",
    image = ":java_image",
    repo_tags = ["locally-built-image:1"],
)

sh_binary(
    name = "docker_image_fixture",
    srcs = [":tarball"],
)

docker_compose_test(
    name = "locally-built-image-test",
    docker_compose_files = [":docker-compose.yml"],
    docker_compose_test_container = "test_container",
    local_image_targets = "locally-built-image-test:tarball",
    data = [":docker_image_fixture"],
)
```

```yaml
services:
  test_container:
    image: locally-built-image:2
    entrypoint: ["cat", "/files/hello.txt"]
```

### junit_docker_compose_test

```
(cd examples && bazel test junit-image-test)
```

In this example, the test source files, dependencies, classpath jars and test image base are passed into the macro. The macro builds a docker image with all of these and then uses the junit standalone jar to execute the tests. You can use some magic customization environment variables in the docker-compose file.

```starlark
load("@rules_docker_compose_test//docker_compose_test:docker_compose_test.bzl", "junit_docker_compose_test")

junit_docker_compose_test(
    name = "junit-image-test",
    docker_compose_files = [":docker-compose.yml"],
    docker_compose_test_container = "test_container",
    test_srcs = glob(["**/*Test.java"]),
    test_deps = ["@maven//:org_junit_jupiter_junit_jupiter_api"],
    classpath_jars = ["@maven//:org_junit_platform_junit_platform_console_standalone"],
    test_image_base = "@openjdk",
)
```

```yaml
services:
  test_container:
    image: junit-image-test:test_container
    entrypoint: ["/busybox/sh", "./test_container_entrypoint.sh"]
    environment:
      - JAVA_HOME=/path/to/jdk/in/custom/image/bin/java
      - JUNIT_PARAMS=--include-classname com.something.integration.*
      - JVM_ARGS=-Dfoo.bar=true
```

#### JUnit console mode (2.1.0+)

Starting with `rules_docker_compose_test` 2.1.0, `junit_docker_compose_test`
defaults to invoking the launcher with the `execute` subcommand, which was
introduced in JUnit 5.10 and is required by JUnit 6.x. This works for callers
on **junit-platform-console-standalone 5.10 or newer**.

Callers still on `junit-platform-console-standalone` ≤ 5.9 can opt out of the
subcommand by setting `junit_console_mode = "legacy"`:

```starlark
junit_docker_compose_test(
    name = "junit-image-test",
    ...,
    junit_console_mode = "legacy",  # omit the `execute` subcommand
)
```

Valid values are `"execute"` (default) and `"legacy"`. The mode is baked into
the test image as the `JUNIT_CONSOLE_MODE` env var.

#### javacopts

You can pass `javacopts` when building the uber junit test binary using `uber_jar_javacopts`.

### go_docker_compose_test

```
(cd examples && bazel test --platforms=@rules_go//go/toolchain:linux_amd64 go-test-image-test)
```

In this example, the test source files, dependencies and test image base are passed into the macro. The macro builds a binary containing the test source files and dependencies which are executed as part of the docker-compose test.

```starlark
load("@rules_docker_compose_test//docker_compose_test:docker_compose_test.bzl", "go_docker_compose_test")

go_docker_compose_test(
    name = "go-test-image-test",
    docker_compose_files = [":docker-compose.yml"],
    docker_compose_test_container = "test_container",
    test_srcs = glob(["**/*_test.go"]),
    test_deps = [],
    test_image_base = "@ubuntu",
)
```

```yaml
services:
  test_container:
    image: go-test-image-test:test_container
    entrypoint: ["tests/go-test-image-test.go_test"]
```

## Composing multiple compose files

`docker_compose_files` accepts a list, so a family of tests that shares most
of a Compose topology can factor the shared services into a base file and
layer per-scenario overrides on top:

```starlark
docker_compose_test(
    name = "multi-compose-file-test",
    docker_compose_files = [
        ":base.yml",
        ":override.yml",
    ],
    docker_compose_test_container = "test_container",
)
```

Files are passed to `docker compose -f a -f b [-f c ...]` in list order, so
later files override earlier ones. See Compose's
[multi-file merge semantics](https://docs.docker.com/reference/compose-file/merge/)
for the exact rules.

See [examples/multi-compose-file-test](examples/multi-compose-file-test) for a
runnable example.

### Keyword-only arguments

All arguments to `docker_compose_test`, `go_docker_compose_test`, and
`junit_docker_compose_test` must be passed by keyword — including `name`.
Positional calls will fail at load time.

## pre_compose_up_script

Sometimes, you may need some logic to run before the compose test containers come up. You can use `pre_compose_up_script` for that purpose. See [examples/pre-compose-up-script-test](examples/pre-compose-up-script-test) for an example.

## post_compose_down_script

Use `post_compose_down_script` to remove resources created by setup hooks. It
runs after `docker compose down`, on success, failure, and termination —
including failures that occur before Compose starts. It corresponds to
`pre_compose_up_script` and is available on all three macros.

## extra_docker_compose_up_args

You can append extra arguments to the `docker compose up` command using `extra_docker_compose_up_args`. See [examples/pre-compose-up-script-test](examples/pre-compose-up-script-test) for an example.

## use_docker_compose_run (setup containers that run to completion)

By default, the rule invokes `docker compose up --exit-code-from <test>`, which
Docker Compose implicitly combines with `--abort-on-container-exit`. This tears
the whole stack down the moment *any* service exits — fatal for the common
pattern where a dedicated "setup" container seeds state (buckets, queues,
fixtures) and exits 0 while downstream services keep running.

Set `use_docker_compose_run = True` to opt into a `docker compose run <test>`
invocation instead. Compose then walks the test service's `depends_on` chain —
honoring every `condition:` gate, including `service_completed_successfully` —
starts the test container, blocks until it exits, and returns its exit code.
The long-lived services (databases, mocks, etc.) keep running throughout and
are torn down with the usual `docker compose down` cleanup.

Compose files using this attribute should declare setup containers with
`restart: "no"` and have dependents gate on `service_completed_successfully`:

```yaml
services:
  setup:
    image: ubuntu:25.04
    restart: "no"
    entrypoint: ["/bin/sh", "-c"]
    command: ["touch /shared/ready"]
    volumes: [shared:/shared]

  test_container:
    image: ubuntu:25.04
    depends_on:
      setup:
        condition: service_completed_successfully
    volumes: [shared:/shared]
    entrypoint: ["/bin/sh", "-c"]
    command: ["test -f /shared/ready"]

volumes:
  shared:
```

```starlark
docker_compose_test(
    name = "setup-exit-test",
    use_docker_compose_run = True,
    docker_compose_files = [":compose.yml"],
    docker_compose_test_container = "test_container",
)
```

See [examples/setup-exit-test](examples/setup-exit-test) for a runnable
example. The attribute is supported on all three macros
(`docker_compose_test`, `go_docker_compose_test`,
`junit_docker_compose_test`).

Services not referenced (directly or transitively) by the test container's
`depends_on` chain will not start under `compose run`. For most real
compose graphs that already use `depends_on` to express the dependency
graph, this is the desired behavior; be aware if your compose file
contains orphan services it relies on starting.

## Releasing

Releases are published to GitHub first, then to the
[Bazel Central Registry](https://github.com/bazelbuild/bazel-central-registry) (BCR).

### 1. Pick the version

Use semantic versioning: a patch bump for fixes, a minor bump for new
backwards-compatible features (including support for a new Bazel major
version), and a major bump for breaking changes. Check what has landed since
the last release:

```sh
git log $(git describe --tags --abbrev=0)..origin/main --oneline
```

### 2. Bump the version in this repo

1. Branch from `main` and set `version` in the `module(...)` call in
   [`MODULE.bazel`](MODULE.bazel). Keep `compatibility_level` unchanged unless the release
   is breaking.
2. Open a PR titled `Update version to X.Y.Z in MODULE.bazel` and merge it
   (example: [#59](https://github.com/salesforce/rules_docker_compose_test/pull/59)).

### 3. Tag the release

Once the bump is on `main`, tag the merge commit and push the tag:

```sh
git fetch origin
git tag vX.Y.Z origin/main
git push origin vX.Y.Z
```

Pushing a `v*.*.*` tag triggers the `create release` workflow
([`.github/workflows/create_release.yml`](.github/workflows/create_release.yml)), which builds
`rules_docker_compose_test-vX.Y.Z.tar.gz` with `git archive` and attaches it
to a new GitHub release. Check the release page to confirm the tarball is
attached.

### 4. Publish to the Bazel Central Registry

In a clone of your fork of [`bazelbuild/bazel-central-registry`](https://github.com/bazelbuild/bazel-central-registry), with your
fork's `main` synced to upstream:

1. Create a branch, e.g. `rules_docker_compose_test-X.Y.Z`.
2. Copy the previous version's directory to the new one:
   `modules/rules_docker_compose_test/<previous>/` to
   `modules/rules_docker_compose_test/X.Y.Z/`.
3. In `X.Y.Z/`:
   - [`MODULE.bazel`](https://github.com/bazelbuild/bazel-central-registry/blob/main/modules/rules_docker_compose_test/2.2.0/MODULE.bazel): replace it with the `MODULE.bazel` from the release
     tarball. It must match the tagged source exactly.
   - [`source.json`](https://github.com/bazelbuild/bazel-central-registry/blob/main/modules/rules_docker_compose_test/2.2.0/source.json): update the version in the `url` and set `integrity` to
     the hash of the release tarball:

     ```sh
     curl -sL https://github.com/salesforce/rules_docker_compose_test/releases/download/vX.Y.Z/rules_docker_compose_test-vX.Y.Z.tar.gz \
       | openssl dgst -sha256 -binary | base64
     ```

     Prefix the output with `sha256-`.
   - [`presubmit.yml`](https://github.com/bazelbuild/bazel-central-registry/blob/main/modules/rules_docker_compose_test/2.2.0/presubmit.yml): keep it in line with the Bazel versions the module
     supports, and use platforms that are still supported on Bazel CI
     (the bot flags end-of-life ones). BCR CI has no Docker daemon, so only
     test targets that don't need `docker compose`.
4. Add `"X.Y.Z"` to the end of the `versions` list in
   [`modules/rules_docker_compose_test/metadata.json`](https://github.com/bazelbuild/bazel-central-registry/blob/main/modules/rules_docker_compose_test/metadata.json).
5. Commit with the message `rules_docker_compose_test@X.Y.Z`, push to your
   fork and open a PR against [`bazelbuild/bazel-central-registry`](https://github.com/bazelbuild/bazel-central-registry) with the
   same title (example:
   [bazel-central-registry#12406](https://github.com/bazelbuild/bazel-central-registry/pull/12406)).

Notes:

- Pushing a branch that includes upstream workflow changes needs a GitHub
  token with the `workflow` scope (`gh auth refresh -h github.com -s workflow`).
  Sync your fork's `main` before branching, or the push can be rejected.
- Address the review comments from `bazel-io` on the PR.
- If a presubmit check fails for a reason that doesn't apply to this module,
  ask the bot to skip it with a PR comment such as
  `@bazel-io skip_check compatibility_level` or
  `@bazel-io skip_check incompatible_flags`. Only do this for checks that
  actually failed.
- Once the maintainers approve and the checks pass, the PR is merged
  automatically.
