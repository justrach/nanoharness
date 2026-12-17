/**
 * Release artifacts (`GET|HEAD /releases/*`): what the `curl | sh` installer
 * and the updaters download. New releases are not copied here: the names that
 * change with each release (`latest.txt`, `manifest.json` and the unversioned
 * `CodeGraff-*` and `Harness-*` aliases) and any versioned name the
 * `harness-releases` bucket does not hold redirect (302) to the GitHub release
 * assets. Objects already in the bucket are still served from it. The route is
 * public, so a path is checked before the bucket sees it.
 */
import type { Env } from "./env";

/** R2's limit on an object key, in bytes. */
const MAX_KEY_BYTES = 1024;

const json = (value: unknown, status = 200): Response =>
  new Response(JSON.stringify(value), {
    status,
    headers: { "content-type": "application/json" }
  });

/** The bucket key a `/releases/…` path names. Undefined for a path that names
 * none: a malformed %-escape (which `decodeURIComponent` throws on), an empty
 * key, one with `..`, or one longer than the bucket takes. */
export const releaseKey = (pathname: string): string | undefined => {
  let key: string;
  try {
    key = decodeURIComponent(pathname.slice("/releases/".length));
  } catch {
    return undefined;
  }
  if (key.length === 0 || key.includes("..")) return undefined;
  if (new TextEncoder().encode(key).length > MAX_KEY_BYTES) return undefined;
  return key;
};

const GITHUB = "https://github.com/justrach/nanoharness/releases";

/** Short, because a redirect target moves with each release. */
const ALIAS_CACHE = "public, max-age=60";
const VERSIONED_CACHE = "public, max-age=300";

/** Names whose content changes with each release: GitHub's `latest` copy. */
const ALIASES = new Set([
  "latest.txt",
  "manifest.json",
  "CodeGraff-macos-arm64.dmg",
  "CodeGraff-windows-x86_64.exe",
  "CodeGraff-windows-x86_64.zip",
  "Harness-macos-arm64.dmg",
  "Harness-windows-x86_64.zip"
]);

/** `harness-<version>-<platform>...`: the version, in a release asset's name. */
const VERSIONED = /^harness-(\d+\.\d+\.\d+)-[A-Za-z0-9._-]+$/;

const redirect = (location: string, cache: string): Response =>
  new Response(null, { status: 302, headers: { location, "cache-control": cache } });

/** Where GitHub serves `key`: the `latest` release for an alias, the tagged
 * release for a versioned name, undefined for any other name. */
export const githubTarget = (key: string): { location: string; cache: string } | undefined => {
  if (ALIASES.has(key)) {
    return { location: `${GITHUB}/latest/download/${encodeURIComponent(key)}`, cache: ALIAS_CACHE };
  }
  const version = VERSIONED.exec(key)?.[1];
  if (version === undefined) return undefined;
  return {
    location: `${GITHUB}/download/v${version}/${encodeURIComponent(key)}`,
    cache: VERSIONED_CACHE
  };
};

/** `GET|HEAD /releases/*`; undefined for any other request. */
export const releaseRoute = async (
  request: Request,
  env: Pick<Env, "RELEASES">,
  url: URL,
  parts: string[]
): Promise<Response | undefined> => {
  if (parts[0] !== "releases" || parts.length < 2) return undefined;
  if (request.method !== "GET" && request.method !== "HEAD") return undefined;
  const key = releaseKey(url.pathname);
  if (key === undefined) return json({ error: "bad request" }, 400);
  const target = githubTarget(key);
  // The aliases never come from the bucket: its copies are from old releases.
  if (target && ALIASES.has(key)) return redirect(target.location, target.cache);
  const object = await env.RELEASES.get(key);
  if (!object) {
    return target ? redirect(target.location, target.cache) : json({ error: "not_found" }, 404);
  }
  // Artifacts are immutable by name.
  const mutable = key.endsWith(".txt") || key.endsWith(".json");
  const headers = new Headers({
    "content-type": key.endsWith(".txt")
      ? "text/plain; charset=utf-8"
      : key.endsWith(".json")
        ? "application/json"
        : "application/octet-stream",
    "content-length": String(object.size),
    "cache-control": mutable ? "public, max-age=60" : "public, max-age=86400, immutable",
    etag: object.httpEtag
  });
  return new Response(request.method === "HEAD" ? null : object.body, { headers });
};
