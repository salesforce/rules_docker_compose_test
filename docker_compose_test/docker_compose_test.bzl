# Copyright (c) 2023, Salesforce, Inc.
# SPDX-License-Identifier: Apache-2

# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at

#     http://www.apache.org/licenses/LICENSE-2.0

# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

load("@rules_pkg//:pkg.bzl", "pkg_tar")
load("@repo_absolute_path//:build_root.bzl",  "BUILD_WORKSPACE_DIRECTORY")
load("@rules_go//go:def.bzl", "go_test")
load("@rules_java//java:java_binary.bzl", "java_binary")
load("@rules_oci//oci:defs.bzl", "oci_image", "oci_load")
load("@rules_shell//shell:sh_binary.bzl", "sh_binary")
load("@rules_shell//shell:sh_test.bzl", "sh_test")

common_tags = [
    "docker", # these tests depend on docker
    "exclusive",  # these tests should run independent of others
    "external",  # test has an external dependency; disable test caching
]

def _test_tags(tags, exclusive):
    # When exclusive = False, tests run concurrently and coordinate through a
    # daemon-global image-load lock in the host's temp dir. The sandbox would
    # give each test action a private temp dir and break that coordination, so
    # non-exclusive tests opt out with no-sandbox. Exclusive tests keep the
    # default (sandboxed) behaviour.
    tags = common_tags + tags
    if exclusive:
        return tags
    return [tag for tag in tags if tag != "exclusive"] + ["no-sandbox"]

_PROJECT_NAME_ALLOWED = "abcdefghijklmnopqrstuvwxyz0123456789-_"

def _project_base_from_name(name):
    # Docker Compose project names accept [a-z0-9_-] and must start with an
    # alphanumeric. Bazel target names allow more (e.g. '.'), so map anything
    # out of range to '_' and prepend 't_' if the first char isn't alphanumeric.
    sanitized = "".join([c if c in _PROJECT_NAME_ALLOWED else "_" for c in name.lower().elems()])
    if not sanitized or sanitized[0] == "-" or sanitized[0] == "_":
        sanitized = "t_" + sanitized
    return sanitized

def _check_compose_files(docker_compose_files):
    # Order in `docker_compose_files` is preserved through to `docker compose
    # -f <file>` in the same order: later files override earlier ones. The
    # explicit type check catches `docker_compose_files = ":foo.yml"` (a
    # leftover from the old singular attr) at the call site rather than
    # deep inside list concatenation.
    if type(docker_compose_files) != "list":
        fail("docker_compose_test: docker_compose_files must be a list of labels, got " + type(docker_compose_files))
    if not len(docker_compose_files):
        fail("docker_compose_test: docker_compose_files must be a non-empty list")

def _test_data(data, compose_files, pre_compose_up_script, post_compose_down_script):
    data = data + compose_files
    if len(pre_compose_up_script):
      data = data + [ pre_compose_up_script ]
    if len(post_compose_down_script):
      data = data + [ post_compose_down_script ]
    return data

def docker_compose_test(
    *,
    name,
    docker_compose_test_container,
    docker_compose_files,
    pre_compose_up_script = "",
    extra_docker_compose_up_args = "",
    local_image_targets = "",
    data = [],
    tags = [],
    size = "large",
    exclusive = True,
    post_compose_down_script = "",
    use_docker_compose_run = False,
    **kwargs):
    _check_compose_files(docker_compose_files)
    data = _test_data(data, docker_compose_files, pre_compose_up_script, post_compose_down_script)
    sh_test(
        name = name,
        srcs = ["@rules_docker_compose_test//docker_compose_test:docker_compose_test.sh"],
        env = _get_env(
            docker_compose_files,
            local_image_targets,
            docker_compose_test_container,
            pre_compose_up_script,
            extra_docker_compose_up_args,
            "" if exclusive else _project_base_from_name(name),
            post_compose_down_script,
            use_docker_compose_run,
        ),
        size = size,
        tags = _test_tags(tags, exclusive),
        data = data,
        **kwargs,
    )

def go_docker_compose_test(
    *,
    name,
    docker_compose_test_container,
    docker_compose_files,
    pre_compose_up_script = "",
    extra_docker_compose_up_args = "",
    local_image_targets = "",
    test_image_base = None,
    test_srcs = [],
    test_deps = [],
    go_test_target_tags = [],
    data = [],
    tags = [],
    size = "large",
    exclusive = True,
    post_compose_down_script = "",
    use_docker_compose_run = False,
    **kwargs,
):
    _check_compose_files(docker_compose_files)
    build_tags = common_tags + tags
    data = _test_data(data, docker_compose_files, pre_compose_up_script, post_compose_down_script)
    if test_image_base == None:
        fail("if you are defining test_srcs, you need to provide a test_image_base")

    go_test(
        name = name + ".go_test",
        srcs = test_srcs,
        deps = test_deps,
        tags = build_tags + go_test_target_tags,
        testonly = True,
    )

    compiled_tests_target = ":" + name + ".go_test"

    pkg_tar(
        name = name + ".compiled_go_test_target",
        srcs = [compiled_tests_target],
        package_dir = "/tests",
        tags = build_tags,
        testonly = True,
    )

    oci_image(
        name = name + ".oci_image",
        base = test_image_base,
        tars = [
          name + ".compiled_go_test_target",
        ],
        tags = build_tags,
        testonly = True,
    )

    oci_load(
        name = docker_compose_test_container,
        image = name + ".oci_image",
        repo_tags = ["%s:%s" % (native.package_name(), docker_compose_test_container)],
        tags = build_tags,
        testonly = True,
    )

    # this builds & installs the test image.
    sh_binary(
        name = name + ".integration_test_image_fixture",
        srcs = [docker_compose_test_container],
        testonly = True,
    )

    data.append(name + ".integration_test_image_fixture")
    if len(local_image_targets):
        local_image_targets += ","
    local_image_targets += "%s:%s" % (native.package_name(), docker_compose_test_container)
    sh_test(
        name = name,
        srcs = ["@rules_docker_compose_test//docker_compose_test:docker_compose_test.sh"],
        env = _get_env(
            docker_compose_files,
            local_image_targets,
            docker_compose_test_container,
            pre_compose_up_script,
            extra_docker_compose_up_args,
            "" if exclusive else _project_base_from_name(name),
            post_compose_down_script,
            use_docker_compose_run,
        ),
        size = size,
        tags = _test_tags(tags, exclusive),
        data = data,
        **kwargs,
    )


def junit_docker_compose_test(
    *,
    name,
    docker_compose_test_container,
    docker_compose_files,
    pre_compose_up_script = "",
    extra_docker_compose_up_args = "",
    local_image_targets = "",
    classpath_jars = [],
    test_image_base = None,
    test_srcs = [],
    test_deps = [],
    uber_jar_javacopts = [],
    data = [],
    tags = [],
    size = "large",
    exclusive = True,
    post_compose_down_script = "",
    junit_console_mode = "execute",
    use_docker_compose_run = False,
    **kwargs):
    _check_compose_files(docker_compose_files)
    build_tags = common_tags + tags
    data = _test_data(data, docker_compose_files, pre_compose_up_script, post_compose_down_script)

    if test_image_base == None:
        fail("if you are defining test_srcs, you need to provide a test_image_base")

    if junit_console_mode not in ("execute", "legacy"):
        fail("junit_docker_compose_test: junit_console_mode must be 'execute' or 'legacy', got '%s'" % junit_console_mode)

    # building an uber jar with test srcs & all dependencies
    java_binary(
        name = name + "_uber_jar",
        srcs = test_srcs,
        testonly = True,
        deps = test_deps,
        resources = test_deps,
        javacopts = uber_jar_javacopts,
        main_class = "not_used",
    )

    # uber jar contains test classes
    pkg_tar(
        name = name + "_uber_jar_tar",
        srcs = [name + "_uber_jar_deploy.jar"],
        testonly = True,
    )

    # these are jars that need to be on the classpath for the junit tests to execute
    pkg_tar(
        name = name + "_required_classpath_jars_tar",
        srcs = classpath_jars,
        testonly = True,
        include_runfiles = True,
    )

    # this is what actually runs the junit jar for your test execution
    pkg_tar(
        name = name + "_test_container_entrypoint",
        srcs = ["@rules_docker_compose_test//docker_compose_test:test_container_entrypoint.sh"],
    )

    oci_image(
        name = name.lower() + "_java_image",
        base = test_image_base,
        env = {"JUNIT_CONSOLE_MODE": junit_console_mode},
        tars = [
          name + "_uber_jar_tar",
          name + "_required_classpath_jars_tar",
          name + "_test_container_entrypoint",
        ],
        tags = build_tags,
        testonly = True,
    )

    oci_load(
        name = docker_compose_test_container,
        image = name.lower() + "_java_image",
        repo_tags = ["%s:%s" % (native.package_name(), docker_compose_test_container)],
        tags = build_tags,
        testonly = True,
    )

    # this builds & installs the test image.
    sh_binary(
        name = name + "_integration_test_image_fixture",
        srcs = [docker_compose_test_container],
        testonly = True,
    )

    data.append(name + "_integration_test_image_fixture")
    if len(local_image_targets):
        local_image_targets += ","
    local_image_targets += "%s:%s" % (native.package_name(), docker_compose_test_container)
    sh_test(
        name = name,
        srcs = ["@rules_docker_compose_test//docker_compose_test:docker_compose_test.sh"],
        env = _get_env(
            docker_compose_files,
            local_image_targets,
            docker_compose_test_container,
            pre_compose_up_script,
            extra_docker_compose_up_args,
            "" if exclusive else _project_base_from_name(name),
            post_compose_down_script,
            use_docker_compose_run,
        ),
        size = size,
        tags = _test_tags(tags, exclusive),
        data = data,
        **kwargs,
    )


def _get_env(
    compose_files,
    local_image_targets,
    docker_compose_test_container,
    pre_compose_up_script,
    extra_docker_compose_up_args,
    docker_compose_project_name = "",
    post_compose_down_script = "",
    use_docker_compose_run = False):
    # Compose files are passed as a newline-separated list so the shell
    # script can iterate without shell-metachar hazards on individual paths.
    # `$(location ...)` is expanded at analysis time so the shell sees the
    # Bazel-resolved runfiles path, not the label string.
    locations = [
        "$(location " + f + ")"
        for f in compose_files
    ]
    env = {
        "WORKSPACE_PATH": BUILD_WORKSPACE_DIRECTORY,
        "DOCKER_COMPOSE_FILES": "\n".join(locations),
        "LOCAL_IMAGE_TARGETS": local_image_targets.replace(":", "/"),
        "DOCKER_COMPOSE_TEST_CONTAINER": docker_compose_test_container,
        "EXTRA_DOCKER_COMPOSE_UP_ARGS": extra_docker_compose_up_args,
    }

    if use_docker_compose_run:
        # Opts the shell driver into `docker compose run <test>` instead
        # of `up --exit-code-from <test>`. Required for compose graphs
        # that include a setup/seeder service that exits cleanly on
        # completion — `up --exit-code-from` implies
        # `--abort-on-container-exit`, which tears the stack down the
        # moment any service exits. `compose run` starts the test's
        # transitive depends_on chain, blocks until the test container
        # exits, and returns its exit code. See docker_compose_test.sh.
        env["USE_DOCKER_COMPOSE_RUN"] = "1"
    if len(docker_compose_project_name):
        env["DOCKER_COMPOSE_PROJECT_BASE"] = docker_compose_project_name
    if len(pre_compose_up_script):
        env["PRE_COMPOSE_UP_SCRIPT"] = "$(location " + pre_compose_up_script + ")"
    if len(post_compose_down_script):
        env["POST_COMPOSE_DOWN_SCRIPT"] = "$(location " + post_compose_down_script + ")"
    return env
