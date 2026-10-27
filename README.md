# magalu-runner-images

Ubuntu cloud images with Docker preinstalled, for [GitLab Runner](https://docs.gitlab.com/runner/) workers on [Magalu Cloud](https://magalu.cloud/), such as the ones that the docker-autoscaler executor creates with [fleeting-plugin-magalucloud](https://gitlab.com/codeinloop/fleeting-plugin-magalucloud).

A worker built from the stock Ubuntu image spends more than a minute in cloud-init installing Docker before it can take its first job. With this image, Docker is already there.

[Português](README.pt-BR.md)

## What the image contains

- The official Ubuntu 24.04 LTS (noble) cloud image for amd64, at a pinned serial. The build checks it against Ubuntu's signed `SHA256SUMS`, signed by the key `D2EB 4462 6FDD C30B 513D 5BB7 1A5D 6C4C 7DB8 7C81`.
- Docker Engine from the Ubuntu archive (`docker.io`) and `pigz`, installed from a dated [Ubuntu archive snapshot](https://snapshot.ubuntu.com/). `docker.service` is enabled. It is Docker Engine only, without buildx or Compose, which is all the docker-autoscaler executor needs.
- `/etc/cloud/cloud.cfg.d/90-docker-group.cfg`, which adds `docker` to the groups of cloud-init's default user. The `ubuntu` user gets Ubuntu's default groups (`adm`, `cdrom`, `dip`, `lxd`, `sudo`) plus `docker`, so it runs `docker` without `sudo`.
- Template cleanup: the cloud-init state and logs, `/etc/machine-id`, the SSH host keys, the `.ssh` directories, the logs, the shell history and the apt cache are removed with `cloud-init clean` and `virt-sysprep`. The apt sources and package lists are the base image's.

Nothing else changes. The image is a compressed QCOW2 with a virtual size of 3.5 GiB; cloud-init grows the root partition to the disk size on the first boot. Each release lists the exact Ubuntu serial and Docker version.

## Downloads and versions

The [Releases page](https://gitlab.com/codeinloop/magalu-runner-images/-/releases) lists every version. Each one publishes three files in the project's public package registry:

```text
https://gitlab.com/api/v4/projects/88115186/packages/generic/ubuntu-noble-docker/<tag>/<image file>
https://gitlab.com/api/v4/projects/88115186/packages/generic/ubuntu-noble-docker/<tag>/SHA256SUMS
https://gitlab.com/api/v4/projects/88115186/packages/generic/ubuntu-noble-docker/<tag>/SHA256SUMS.bundle
```

The image file is named `noble-<Ubuntu serial>-docker-<Docker version>.qcow2`, for example `noble-20260926-docker-29.1.3.qcow2`. To verify a download:

```sh
sha256sum --check SHA256SUMS
cosign verify-blob --bundle SHA256SUMS.bundle \
  --certificate-identity "https://gitlab.com/codeinloop/magalu-runner-images//.gitlab-ci.yml@refs/tags/<tag>" \
  --certificate-oidc-issuer https://gitlab.com \
  SHA256SUMS
```

Versions are `vMAJOR.MINOR.PATCH` tags, and nobody creates them by hand. [semantic-release](https://semantic-release.org/) picks the next version from the [Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/) that reach `main`:

- `feat` gives a minor version, for example for a new base serial or a new Docker version.
- `fix` or `perf` gives a patch version, for example for a fix in the build.
- A revert made with `git revert`, whose message says `This reverts commit <sha>.`, gives a patch version.
- A breaking change, marked with `!` after the type or with a `BREAKING CHANGE:` footer, gives a major version, for example for a new Ubuntu release or a change in what the image guarantees.
- Other types, such as `docs`, `ci`, `test` or `chore`, give no release.

Only the commits that reach `main` count. A squash merge leaves a single commit whose message is, by default, the merge request title, so that title must be a Conventional Commit too.

The first release is v1.0.0. See [CI](#ci) for how a release is made.

## Import into Magalu Cloud

Magalu Cloud imports custom images only from a presigned URL of its own Object Storage. It rejects any other URL, a GitLab download URL included, with `create_custom_image_url_error`. The image therefore has to go through a bucket.

### With the script

`scripts/import-to-magalu.sh` does the whole import:

```sh
scripts/import-to-magalu.sh --version v1.0.0 --bucket my-private-bucket
```

It:

1. downloads `SHA256SUMS` and its signature bundle for the tag, and checks the signature when `cosign` is installed;
2. refuses to go on if a custom image with the same name already exists, so it never creates a duplicate;
3. downloads the image and checks its SHA-256;
4. uploads it to the bucket under `ubuntu-noble-docker/<tag>/`;
5. creates a presigned GET URL that is valid for 12 hours, as Magalu's import guide recommends (`--url-expiry`, at most 24 hours). The URL is never printed: it goes to the mgc CLI through a file that only your user can read (`--url %file`), so it does not show in the process list, and the file is removed when the script ends;
6. creates the custom image (`linux`, `x86/64`, `unlicensed`, minimum 10 GB of disk, 1 GB of RAM and 1 vCPU), and waits for at most `--wait` minutes (60 by default). `pending`, `creating` and `importing` mean the import is still running. `active` is success, and any other status ends the import as a failure. A failed status read is retried a few times. Each mgc call has its own time limit, and the upload has `--upload-timeout` minutes (60 by default);
7. deletes the uploaded object once the import is `active` or has failed, unless `--keep-object` is given. If the script stops while the import may still be running (the wait ran out, the status could not be read, or it was interrupted), it keeps the object and says so, so that the import can finish; delete it afterwards.

By default the image name is the file name with dots replaced by dashes, for example `noble-20260926-docker-29-1-3`, because Magalu image names allow only letters, digits, dashes and underscores. `--name`, `--region`, `--disk`, `--ram` and `--vcpu` change the defaults, and `--help` lists every option.

It needs:

- the [mgc CLI](https://docs.magalu.cloud/docs/devops-tools/cli-mgc/overview) 0.44.0 or newer, the first version with the custom image commands, logged in to the tenant, with an Object Storage API key;
- `curl`, `jq` and `sha256sum`, plus `cosign` to check the signature;
- an existing, private bucket.

Magalu's import guide asks for a presigned URL that stays valid for at least 12 hours, so that a slow import does not lose access halfway. That lifetime does not keep the image exposed: the script deletes the object as soon as the import is active or has failed, and from then on the URL leads nowhere. The object is kept only when the script stops while the import may still be running, so that the import can finish; delete it once the image is active. If an import fails, delete the failed custom image with `mgc virtual-machine images custom delete --id <id>` and run the script again.

### By hand

The same steps with the mgc CLI:

```sh
version=v1.0.0
file=noble-20260926-docker-29.1.3.qcow2
base="https://gitlab.com/api/v4/projects/88115186/packages/generic/ubuntu-noble-docker/${version}"
curl -fLO "${base}/SHA256SUMS" -fLO "${base}/${file}"
sha256sum --check SHA256SUMS
mgc object-storage objects upload --src "${file}" --dst "my-private-bucket/${file}"
url="$(mgc object-storage objects presign --dst "my-private-bucket/${file}" --method GET --expires-in 12h -o json | jq -r .url)"
mgc virtual-machine images custom create \
  --name noble-20260926-docker-29-1-3 --url "${url}" \
  --platform linux --architecture x86/64 --license unlicensed \
  --version "${version}" \
  --requirements.disk 10 --requirements.ram 1 --requirements.vcpu 1
unset url
mgc virtual-machine images custom list --name noble-20260926-docker-29-1-3
```

Once the image is `active`, delete the object with `mgc object-storage objects delete --dst "my-private-bucket/${file}"`, which also makes the presigned URL useless.

The request that the CLI sends, `POST /v1/images/custom`, looks like this:

```json
{
  "name": "noble-20260926-docker-29-1-3",
  "url": "<Object Storage presigned URL>",
  "platform": "linux",
  "architecture": "x86/64",
  "license": "unlicensed",
  "version": "v1.0.0",
  "description": "Ubuntu 24.04 with Docker, noble-20260926-docker-29.1.3.qcow2",
  "requirements": {"disk": 10, "ram": 1, "vcpu": 1}
}
```

`requirements.disk` and `requirements.ram` are in GB.

## Use it in the runner

In the runner's `config.toml`, point the plugin at the imported image:

```toml
[runners.autoscaler.plugin_config]
  image = "noble-20260926-docker-29-1-3"

[runners.autoscaler.connector_config]
  username = "ubuntu"
```

The plugin README lists the open question about [custom images](https://gitlab.com/codeinloop/fleeting-plugin-magalucloud#known-limitations) under its known limitations.

The worker cloud-init (`user_data_file`) no longer needs to install Docker. Remove the `apt-get update`, the `docker.io` install, `usermod -aG docker ubuntu` and `systemctl enable --now docker`, and keep only what is specific to your runner. If your cloud-init has a `users:` list, keep `default` in it, otherwise cloud-init does not create the `ubuntu` user and its groups.

## Build it yourself

The build runs on Ubuntu 24.04, as root, in a throwaway container or VM: `scripts/ci-tools.sh` points the apt sources at the snapshot. Before that it installs `ca-certificates` at the fixed version `20240203` from the `noble` release pocket, which never changes, so that apt can reach the snapshot over HTTPS; the snapshot then upgrades it. It needs no KVM: libguestfs and qemu fall back to emulation, which is slower. The pinned values are in `.gitlab-ci.yml`.

```sh
export APT_SNAPSHOT=20261012T000000Z UBUNTU_SERIAL=20260926 UBUNTU_KEY_FINGERPRINT=D2EB44626FDDC30B513D5BB71A5D6C4C7DB87C81
scripts/ci-tools.sh libguestfs-tools isc-dhcp-client linux-image-virtual qemu-utils qemu-system-x86 python3-yaml curl gnupg cloud-image-utils
scripts/fetch-base.sh
scripts/build.sh
scripts/boot-test.sh
```

The image and `image.env`, which records its name, size, SHA-256, Ubuntu serial and Docker version, land in `build/`.

## CI

- Merge request pipelines lint the scripts (`shellcheck`) and the pipeline (`yamllint`). They build the image and boot-test it only when `.gitlab-ci.yml`, `guest/`, `keys/` or `scripts/` change. The boot test starts the image under qemu with a NoCloud seed and waits for cloud-init. It then checks that cloud-init finished without errors, that the `ubuntu` user is in the `docker` group, that `docker info` and `docker run` work as `ubuntu` without `sudo`, that the SSH host keys and the machine ID were regenerated, and that the root partition grew.
- Merge requests that change `.gitlab-ci.yml`, `.releaserc.json` or `ci/release/` also check the semantic-release setup, without a token.
- A push to `main` runs only the `semantic-release` job. It reads the commits since the last `vX.Y.Z` tag and stops if none of them calls for a release. Otherwise it pushes the next tag and creates the GitLab release, with notes generated from the commits. It never commits to `main`.
- The pipeline of that tag builds and boot-tests the image, signs `SHA256SUMS` keyless with cosign, publishes the files to the package registry, and checks that they download without credentials. Its `release` job then fills in the release: it renames it to `vX.Y.Z: Ubuntu 24.04 <serial> with Docker <version>`, appends the image details to the notes and adds the links to the three files. If the release does not exist, for example because semantic-release stopped after pushing the tag, the job creates it, and that release then has only the image details, with no notes generated from the commits.
- semantic-release creates the release as soon as it pushes the tag, so the release shows no files while its tag pipeline is still running, and `scripts/import-to-magalu.sh --version` fails for that tag until the tag pipeline publishes them. If the tag pipeline fails, retry the failed jobs (the `release` job is safe to retry) or fix forward with a `fix:` commit.
- Only the `semantic-release` job needs a CI/CD variable (see [Release setup](#release-setup)). The other jobs need no variables or secrets, and CI never talks to Magalu Cloud.

### Release setup

The `semantic-release` job needs a CI/CD variable named `GITLAB_TOKEN`, set by a Maintainer:

- The value is a GitLab access token with the `api` and `write_repository` scopes, to create the release and push the tag: a personal access token of a service account, or a project access token. The token's user needs the **Maintainer** role in this project, because only Maintainers may create the protected `v*` tags. `main` stays protected with "Allowed to push" set to No one: semantic-release pushes only the tag, never `main`.
- The variable is **Protected** (only pipelines on protected branches and tags get it), **Masked** and **Hidden**.
- Its environment scope is `semantic-release`, so that only the `semantic-release` job gets it, and not every job of the tag pipelines.
- Access tokens expire. Renew the token before its expiry date, otherwise the `semantic-release` job fails and nothing is released.

The tag must be pushed with this token, not with the CI/CD job token: a push made with the job token does not start a pipeline, so the release would get no image.

## License

The scripts and documents in this repository are under the [MIT License](LICENSE). The images contain Ubuntu and Docker software, each under its own licenses, listed in the image under `/usr/share/doc/*/copyright`.
