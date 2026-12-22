export interface GitHubRelease {
  tag_name: string
  published_at: string | null
  draft: boolean
  prerelease: boolean
  assets: { name: string }[]
}

/**
 * The names a release's files can start with, newest first. The app was called Bardo
 * until its first Parlans release; older releases keep their files and their name.
 */
export const APP_NAMES = ["Parlans", "Bardo"] as const
export type AppName = (typeof APP_NAMES)[number]

export interface Offer {
  entry: GitHubRelease
  version: string
  /** What the files, and so the installed app, are called. */
  app: AppName
}

export const dmgName = (app: AppName, version: string) => `${app}-${version}.dmg`
export const installerNames = (app: AppName, version: string) => [`${app}-${version}-Setup-x64.exe`, `${app}-${version}-Setup-arm64.exe`]

function newest(releases: GitHubRelease[], names: (app: AppName, version: string) => string[]): Offer | undefined {
  for (const entry of releases) {
    const version = entry.tag_name.replace(/^v/, "")
    const app = APP_NAMES.find(name => names(name, version).every(file => entry.assets.some(asset => asset.name === file)))
    if (app) return { entry, version, app }
  }
}

/** The newest release that carries a DMG, under either name. */
export const newestMac = (releases: GitHubRelease[]) => newest(releases, (app, version) => [dmgName(app, version)])

/** The newest release that carries both Windows installers, under the same name. */
export const newestWindows = (releases: GitHubRelease[]) => newest(releases, installerNames)
