# private-ai-launcher

A public, auditable **trust-root** image for running `private-ai-gateway` inside a
dstack/Phala **TDX confidential VM**. The image ships only build toolchains
(rust + uv) and an entrypoint — no application source. At boot it:

```
clone (pinned commits) → build (cargo / uv) → supervise
```

cloning the gateway repo at the pinned `GATEWAY_*` commit, building it, and
running it under supervisord. The attestation-verification code is the gateway's
own vendored `confidential_verifier` package, so it is covered by the same gateway
commit — no separate verifier repo is cloned. Because the running bytes come from
an audited public commit and the image carries no source, the attestation covers a
fully open, reproducible build.

## Build and pin the image

Push a version tag (or run the `build-launcher-image` workflow from the Actions
tab). It builds `linux/amd64` reproducibly and pushes
`ghcr.io/<owner>/private-ai-launcher`:

```bash
git tag 0.1.6 && git push origin 0.1.6
```

The run logs the pushed `@sha256:` digest. Pin that digest in your app-compose.

The first push creates a **private** GHCR package. Set it to public, or the CVM
cannot pull the image at boot. The `Dockerfile` pins its base images by digest
and installs apt packages from a fixed snapshot.debian.org date; bump them
deliberately.

## Reproduce the image

Anyone can rebuild a released image from source and get the same digest. Check
out the commit it was built from (its release tag; the image also records it in
`/etc/private-ai-launcher/source`) and build the way CI does: the same BuildKit
version, `linux/amd64`, `SOURCE_DATE_EPOCH=0`, `rewrite-timestamp`, OCI media
types, no buildx provenance or SBOM, and that commit as `LAUNCHER_COMMIT`.

```bash
git checkout <commit>
docker buildx create --name launcher-repro --driver docker-container \
  --driver-opt image=moby/buildkit:v0.35.1@sha256:baf6138eb8c37644800c7c913fba051e840ebb9ba13eaf92d92ef9a1712d0b4c
SOURCE_DATE_EPOCH=0 docker buildx build --builder launcher-repro --no-cache \
  --platform linux/amd64 --provenance=false --sbom=false \
  --build-arg LAUNCHER_COMMIT=$(git rev-parse HEAD) \
  --output type=oci,dest=launcher.tar,oci-mediatypes=true,rewrite-timestamp=true .
tar -xOf launcher.tar index.json | jq -r '.manifests[0].digest'
```

The printed digest must equal the pinned one: the `@sha256:` in your app-compose,
or the one `docker buildx imagetools inspect ghcr.io/redpill-ai/private-ai-launcher:<tag>`
shows.

## Verify the build provenance

CI signs a build provenance attestation for each pushed image. It is stored
next to the image and does not change its digest. It ties the digest to the
workflow run and commit that built it:

```bash
gh attestation verify oci://ghcr.io/redpill-ai/private-ai-launcher@sha256:<digest> \
  --repo redpill-ai/private-ai-launcher --deny-self-hosted-runners
```

## Deploy

Via a dstack/Phala **app-compose you maintain** (kept with your deployment, not in
this repo). In it:

1. Reference the launcher image by its `@sha256` digest (from the build workflow).
2. Set the pinned source `PRIVATE_AI_GATEWAY_REPO_URL` / `PRIVATE_AI_GATEWAY_REPO_COMMIT`
   (audited full SHA) as literal env — it is measured into the attestation and also
   pins the gateway's vendored verifier package.
3. Optionally (recommended) also pin `PRIVATE_AI_GATEWAY_SOURCE_SHA256`, a
   SHA-256 digest of the commit's content, as literal env. A commit id is a
   SHA-1 hash; when this is set the launcher refuses to build a checkout whose
   content does not match it. Compute it from any clone of the gateway repo:

   ```bash
   ./source-sha256.sh <path-to-gateway-clone> <commit>
   ```

   It is the SHA-256 of `<mode> <sha256 of blob> <path>\0` for every entry of
   `git ls-tree -r -z --full-tree <commit>`, in that order (a submodule entry uses
   its commit id). It depends only on the commit's tree, not on the git version,
   git config or `.gitattributes`.
4. Provide the runtime configuration as **dstack encrypted secrets** (`${VAR}`).
5. `phala deploy` it (+ secrets), then verify the attestation against the CVM URL.

## Notes
- Determinism: builds use `cargo --release --locked` and `uv sync --frozen`. The
  entrypoint empties the cargo and uv caches before every build, so each boot is
  a clean build of the pinned commit. After the build it adds `LAUNCHER_SOURCE`
  (this image's source commit), `BUILD_OUTPUT_SHA256` (the gateway binary's
  hash) and `SOURCE_SHA256` (the source pin, when set) to the gateway's
  `gateway.conf`. A clean build takes about 90 s on 8 vCPUs and about 1.4 GB of
  container disk, so every container start costs that.
- supervisord runs the built processes with per-process `autorestart` and streams
  their logs (and its own events) to the container stdout — `docker logs` and
  dstack's log view show them, `supervisorctl status` reports state. A
  container-level `restart: always` backstops supervisord/host failure.
