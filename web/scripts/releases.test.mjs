import assert from "node:assert/strict"
import test from "node:test"
import { newestMac, newestWindows } from "../src/lib/releases.ts"

const release = (version, ...names) => ({
  tag_name: `v${version}`, published_at: "2026-12-22T00:00:00Z", draft: false, prerelease: false, assets: names.map(name => ({ name })),
})
const bardo = release("1.3.0", "Bardo-1.3.0.dmg", "Bardo-1.3.0-Setup-x64.exe", "Bardo-1.3.0-Setup-arm64.exe")

test("releases published as Bardo are still offered", () => {
  assert.deepEqual([newestMac([bardo]).app, newestMac([bardo]).version], ["Bardo", "1.3.0"])
  assert.equal(newestWindows([bardo]).app, "Bardo")
})

test("a Parlans release replaces them", () => {
  const parlans = release("1.4.0", "Parlans-1.4.0.dmg", "Parlans-1.4.0-Setup-x64.exe", "Parlans-1.4.0-Setup-arm64.exe")
  assert.deepEqual([newestMac([parlans, bardo]).app, newestMac([parlans, bardo]).version], ["Parlans", "1.4.0"])
  assert.equal(newestWindows([parlans, bardo]).app, "Parlans")
})

test("a Mac-only Parlans release keeps the Bardo installers for Windows", () => {
  const releases = [release("1.4.0", "Parlans-1.4.0.dmg"), bardo]
  assert.equal(newestMac(releases).app, "Parlans")
  assert.deepEqual([newestWindows(releases).app, newestWindows(releases).version], ["Bardo", "1.3.0"])
})

test("mixed names, another version or a missing file do not count", () => {
  const mixed = release("1.4.0", "Parlans-1.4.0-Setup-x64.exe", "Bardo-1.4.0-Setup-arm64.exe", "Parlans-1.3.9.dmg")
  assert.equal(newestWindows([mixed, bardo]).version, "1.3.0")
  assert.equal(newestMac([mixed]), undefined)
})
