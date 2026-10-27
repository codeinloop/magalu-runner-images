const DETAILS_HEADING = "### Image";
const REQUEST_TIMEOUT_MS = 30000;

function requireEnv(name) {
  const value = process.env[name];
  if (!value) {
    throw new Error(`${name} is not set: run this in the release job of a GitLab CI/CD tag pipeline, after publish`);
  }
  return value;
}

function networkDetail(error) {
  const cause = error.cause;
  if (!cause) {
    return error.message;
  }
  const code = cause.code ?? "";
  const message = cause.message || (cause.errors ?? []).map((inner) => inner.message).join("; ");
  if (code && message.includes(code)) {
    return `${error.message}: ${message}`;
  }
  return `${error.message}: ${[code, message].filter(Boolean).join(" ")}`;
}

async function call(jobToken, method, url, body) {
  const headers = { "JOB-TOKEN": jobToken };
  if (body !== undefined) {
    headers["Content-Type"] = "application/json";
  }
  let status;
  let text;
  try {
    const response = await fetch(url, {
      method,
      headers,
      body: body === undefined ? undefined : JSON.stringify(body),
      signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
    });
    status = response.status;
    text = await response.text();
  } catch (error) {
    throw new Error(`${method} ${url} failed: ${networkDetail(error)}`);
  }
  let data = text;
  try {
    data = text ? JSON.parse(text) : null;
  } catch {
  }
  return { status, data };
}

function expect(result, status, action) {
  if (result.status !== status) {
    const detail = typeof result.data === "string" ? result.data : JSON.stringify(result.data);
    throw new Error(`could not ${action}: HTTP ${result.status} ${detail}`);
  }
  return result.data;
}

function withDetails(description, details) {
  const lines = (description ?? "").split(/\r?\n/);
  const start = lines.lastIndexOf(DETAILS_HEADING);
  const notes = (start === -1 ? lines : lines.slice(0, start)).join("\n").trimEnd();
  return notes ? `${notes}\n\n${details}` : details;
}

async function main() {
  const tag = requireEnv("CI_COMMIT_TAG");
  const apiUrl = requireEnv("CI_API_V4_URL");
  const projectId = requireEnv("CI_PROJECT_ID");
  const projectUrl = requireEnv("CI_PROJECT_URL");
  const jobToken = requireEnv("CI_JOB_TOKEN");
  const packageName = requireEnv("PACKAGE_NAME");
  const image = {
    file: requireEnv("IMAGE_FILE"),
    sha256: requireEnv("IMAGE_SHA256"),
    fileBytes: requireEnv("IMAGE_FILE_BYTES"),
    virtualBytes: requireEnv("IMAGE_VIRTUAL_BYTES"),
    ubuntuSerial: requireEnv("IMAGE_UBUNTU_SERIAL"),
    dockerPackage: requireEnv("IMAGE_DOCKER_PACKAGE"),
    dockerVersion: requireEnv("IMAGE_DOCKER_VERSION"),
  };

  const projectApi = `${apiUrl}/projects/${encodeURIComponent(projectId)}`;
  const releaseApi = `${projectApi}/releases/${encodeURIComponent(tag)}`;
  const packageUrl = `${apiUrl}/projects/${projectId}/packages/generic/${packageName}/${tag}`;
  const imageUrl = `${packageUrl}/${image.file}`;

  const wantedName = `${tag}: Ubuntu 24.04 ${image.ubuntuSerial} with Docker ${image.dockerVersion}`;
  const details = [
    DETAILS_HEADING,
    "",
    `Ubuntu 24.04 (noble) cloud image serial \`${image.ubuntuSerial}\` with Docker Engine \`${image.dockerPackage}\` from the Ubuntu archive.`,
    "",
    `- Image: \`${image.file}\`, QCOW2, ${image.fileBytes} bytes, virtual size ${image.virtualBytes} bytes`,
    `- SHA-256: \`${image.sha256}\``,
    `- Download: ${imageUrl}`,
    "",
    `Magalu Cloud imports custom images only from an Object Storage presigned URL. Use \`scripts/import-to-magalu.sh --version ${tag} --bucket <private bucket>\`, described in the README.`,
  ].join("\n");
  const wantedLinks = [
    { name: image.file, url: imageUrl, link_type: "image" },
    { name: "SHA256SUMS", url: `${packageUrl}/SHA256SUMS`, link_type: "other" },
    { name: "SHA256SUMS.bundle", url: `${packageUrl}/SHA256SUMS.bundle`, link_type: "other" },
  ];

  const readRelease = async () => {
    const found = await call(jobToken, "GET", releaseApi);
    return found.status === 404 ? null : expect(found, 200, `read the release ${tag}`);
  };

  let release = await readRelease();
  if (!release) {
    console.log(`Release ${tag} does not exist; creating it.`);
    const created = await call(jobToken, "POST", `${projectApi}/releases`, {
      tag_name: tag,
      name: wantedName,
      description: details,
    });
    if (created.status === 409) {
      console.log(`Release ${tag} was created in the meantime; reading it again.`);
      release = await readRelease();
      if (!release) {
        throw new Error(`could not read the release ${tag}: HTTP 404 after the create returned HTTP 409`);
      }
    } else {
      release = expect(created, 201, `create the release ${tag}`);
      console.log(`Created release ${tag}`);
    }
  }

  const wantedDescription = withDetails(release.description, details);
  if (release.name === wantedName && (release.description ?? "").trimEnd() === wantedDescription) {
    console.log(`Release ${tag} name and description are already up to date`);
  } else {
    expect(
      await call(jobToken, "PUT", releaseApi, { name: wantedName, description: wantedDescription }),
      200,
      `update the release ${tag}`,
    );
    console.log(`Updated the name and description of release ${tag}`);
  }

  const links = expect(await call(jobToken, "GET", `${releaseApi}/assets/links?per_page=100`), 200, "list the release links");
  for (const want of wantedLinks) {
    const have = links.find((link) => link.name === want.name) ?? links.find((link) => link.url === want.url);
    if (!have) {
      expect(await call(jobToken, "POST", `${releaseApi}/assets/links`, want), 201, `add the link ${want.name}`);
      console.log(`Added link ${want.name}`);
    } else if (have.name === want.name && have.url === want.url && have.link_type === want.link_type) {
      console.log(`Link ${want.name} is already up to date`);
    } else {
      expect(await call(jobToken, "PUT", `${releaseApi}/assets/links/${have.id}`, want), 200, `update the link ${want.name}`);
      console.log(`Updated link ${want.name}`);
    }
  }

  console.log(`Release ${tag}: ${projectUrl}/-/releases/${encodeURIComponent(tag)}`);
}

try {
  await main();
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}
