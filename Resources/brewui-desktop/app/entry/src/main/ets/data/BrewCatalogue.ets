import http from '@ohos.net.http';
import fileIo from '@ohos.file.fs';

const API = 'https://harmonybrew.atomgit.com/api/';
const CACHE_TTL = 60 * 60 * 1000;
let cacheDirectory: string = '';

export function configureCatalogueCache(directory: string): void {
  cacheDirectory = directory;
}

export type CatalogueKind = 'formula' | 'cask';

interface CatalogueEnvelope { payload?: string; }
interface CatalogueVersions { stable?: string; }
interface CaskDependencies { formula?: string[]; cask?: string[]; }
interface CatalogueRow {
  name?: string | string[];
  full_name?: string;
  token?: string;
  full_token?: string;
  tap?: string;
  desc?: string;
  license?: string;
  homepage?: string;
  ruby_source_path?: string;
  versions?: CatalogueVersions;
  version?: string;
  aliases?: string[];
  oldnames?: string[];
  old_tokens?: string[];
  dependencies?: string[];
  depends_on?: CaskDependencies;
}

export interface CataloguePackage {
  id: string;
  kind: CatalogueKind;
  name: string;
  fullName: string;
  displayName: string;
  tap: string;
  desc: string;
  license: string;
  homepage: string;
  sourceUrl: string;
  version: string;
  aliases: string[];
  deps: string[];
}

interface CachedCatalogue { fetchedAt: number; packages: CataloguePackage[]; etag?: string; }
interface HeaderLike { etag?: string; ETag?: string; }
const background = new Map<CatalogueKind, Promise<CataloguePackage[]>>();
const cache = new Map<CatalogueKind, CachedCatalogue>();
const pending = new Map<CatalogueKind, Promise<CataloguePackage[]>>();

function responseEtag(response: http.HttpResponse): string {
  try {
    const raw = typeof response.header === 'string' ? response.header : JSON.stringify(response.header);
    const parsed = JSON.parse(raw) as HeaderLike;
    return parsed.etag ?? parsed.ETag ?? '';
  } catch (error) {
    return '';
  }
}

function cacheFile(kind: CatalogueKind): string {
  return cacheDirectory + '/brewui-catalogue-' + kind + '.json';
}

function readDiskCache(kind: CatalogueKind): CachedCatalogue | undefined {
  if (cacheDirectory.length === 0) return undefined;
  try {
    const raw = fileIo.readTextSync(cacheFile(kind));
    const parsed = JSON.parse(raw) as CachedCatalogue;
    if (!parsed || typeof parsed.fetchedAt !== 'number' || !Array.isArray(parsed.packages)) return undefined;
    return parsed;
  } catch (error) {
    return undefined;
  }
}

function writeDiskCache(kind: CatalogueKind, data: CachedCatalogue): void {
  if (cacheDirectory.length === 0) return;
  try {
    const file = fileIo.openSync(cacheFile(kind),
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, JSON.stringify(data));
    } finally {
      fileIo.closeSync(file);
    }
  } catch (error) {
    // Cache writes are best-effort; the online catalogue remains the source of truth.
  }
}

async function fetchCatalogue(kind: CatalogueKind, cached?: CachedCatalogue): Promise<CataloguePackage[]> {
  const client = http.createHttp();
  try {
    let requestHeaders: Object = JSON.parse('{}') as Object;
    if (cached?.etag) {
      requestHeaders = JSON.parse('{"If-None-Match":' + JSON.stringify(cached.etag) + '}') as Object;
    }
    const response = await client.request(API + kind + '.jws.json', {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 8000,
      readTimeout: 20000,
      maxLimit: 32 * 1024 * 1024,
      header: requestHeaders,
    });
    if (response.responseCode === 304 && cached) {
      const refreshed: CachedCatalogue = {
        fetchedAt: Date.now(),
        packages: cached.packages,
        etag: responseEtag(response) || cached.etag,
      };
      cache.set(kind, refreshed);
      writeDiskCache(kind, refreshed);
      return refreshed.packages;
    }
    if (response.responseCode !== 200 || typeof response.result !== 'string') {
      throw new Error('Harmonybrew catalogue HTTP ' + response.responseCode);
    }
    const envelope = JSON.parse(response.result) as CatalogueEnvelope;
    if (typeof envelope.payload !== 'string') throw new Error('Invalid Harmonybrew catalogue envelope');
    const payload = JSON.parse(envelope.payload) as CatalogueRow[] | Record<string, CatalogueRow>;
    let items: CatalogueRow[];
    if (Array.isArray(payload)) {
      items = payload;
    } else if (kind === 'cask' && payload && typeof payload === 'object' && Object.keys(payload).length === 0) {
      // Harmonybrew currently publishes its empty cask catalogue as an object.
      items = [];
    } else {
      throw new Error('Invalid Harmonybrew catalogue payload');
    }

    const packages: CataloguePackage[] = [];
    for (const item of items) {
      const name = kind === 'formula' && typeof item.name === 'string' ? item.name : item.token;
      if (!name) continue;
      const shortName = (kind === 'formula' ? item.full_name : item.full_token) || name;
      const fullName = item.tap && !shortName.includes('/') ? item.tap + '/' + shortName : shortName;
      packages.push({
        id: kind + ':' + fullName, kind, name, fullName,
        displayName: Array.isArray(item.name) ? item.name[0] || name : name,
        tap: item.tap ?? '', desc: item.desc ?? '', license: item.license ?? '', homepage: item.homepage ?? '',
        sourceUrl: item.tap === 'harmonybrew/core' && item.ruby_source_path ?
          'https://atomgit.com/Harmonybrew/homebrew-core/blob/main/' + item.ruby_source_path : '',
        version: (kind === 'formula' ? item.versions?.stable : item.version) ?? '',
        aliases: kind === 'formula' ? (item.aliases ?? []).concat(item.oldnames ?? []) : (item.old_tokens ?? []),
        deps: kind === 'formula' ? (item.dependencies ?? []) :
          (item.depends_on?.formula ?? []).concat(item.depends_on?.cask ?? []),
      });
    }
    const snapshot: CachedCatalogue = {
      fetchedAt: Date.now(),
      packages,
      etag: responseEtag(response) || cached?.etag,
    };
    cache.set(kind, snapshot);
    writeDiskCache(kind, snapshot);
    return packages;
  } finally {
    client.destroy();
  }
}

function startBackgroundRefresh(
  kind: CatalogueKind,
  cached: CachedCatalogue,
  onUpdated: (packages: CataloguePackage[]) => void,
): void {
  if (background.has(kind)) return;
  const request = fetchCatalogue(kind, cached)
    .then((packages: CataloguePackage[]) => {
      onUpdated(packages);
      return packages;
    })
    .catch(() => cached.packages);
  background.set(kind, request);
  request.finally(() => {
    if (background.get(kind) === request) background.delete(kind);
  });
}

export async function loadCatalogue(kind: CatalogueKind, refresh: boolean,
  onUpdated?: (packages: CataloguePackage[]) => void): Promise<CataloguePackage[]> {
  let cached = cache.get(kind);
  if (!cached) {
    cached = readDiskCache(kind);
    if (cached) cache.set(kind, cached);
  }
  if (!refresh && cached) {
    if (Date.now() - cached.fetchedAt < CACHE_TTL) return cached.packages;
    if (onUpdated) {
      startBackgroundRefresh(kind, cached, onUpdated);
      return cached.packages;
    }
  }
  const loading = pending.get(kind);
  if (loading) return loading;
  const request = fetchCatalogue(kind, cached);
  pending.set(kind, request);
  try {
    return await request;
  } catch (error) {
    if (!refresh && cached) return cached.packages;
    throw new Error((error as Error).message);
  } finally {
    pending.delete(kind);
  }
}

export function searchCatalogue(packages: CataloguePackage[], input: string): CataloguePackage[] {
  const query = input.trim().toLowerCase();
  return packages.filter((pkg: CataloguePackage) => !query || pkg.fullName.toLowerCase().includes(query) ||
    pkg.displayName.toLowerCase().includes(query) || pkg.desc.toLowerCase().includes(query) ||
    pkg.aliases.some((name: string) => name.toLowerCase().includes(query)))
    .sort((left: CataloguePackage, right: CataloguePackage) => {
      const a = left.name.toLowerCase();
      const b = right.name.toLowerCase();
      if ((a === query) !== (b === query)) return a === query ? -1 : 1;
      if (a.startsWith(query) !== b.startsWith(query)) return a.startsWith(query) ? -1 : 1;
      const aInName = a.includes(query);
      const bInName = b.includes(query);
      if (aInName !== bInName) return aInName ? -1 : 1;
      return a.localeCompare(b);
    });
}
