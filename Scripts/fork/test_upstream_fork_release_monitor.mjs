#!/usr/bin/env node

import assert from "node:assert/strict";

import { pendingReleases } from "./upstream-fork-release-monitor.mjs";

const release = (tag, publishedAt, extra = {}) => ({ tag_name: tag, published_at: publishedAt, ...extra });
const releases = [
  release("v0.85.0.3-mobile.3.6.0", "2026-12-02T08:53:33Z"),
  release("v0.88.0.1-mobile.3.7.0", "2026-12-20T00:00:00Z"),
  release("v0.88.0.2-mobile.3.7.0", "2026-12-21T00:00:00Z", { prerelease: true }),
  release("v0.86.0.1-mobile.3.6.1", "2026-12-10T00:00:00Z"),
  release("v0.89.0.1-mobile.3.8.0", "2026-12-22T00:00:00Z", { draft: true }),
];
// The fork branch already contains v0.85.0.3; the two releases after it are not merged yet.
const ahead = { "v0.85.0.3-mobile.3.6.0": 0, "v0.86.0.1-mobile.3.6.1": 4, "v0.88.0.1-mobile.3.7.0": 9 };
const asked = [];
const aheadBy = async (tag) => {
  asked.push(tag);
  assert.ok(tag in ahead, `unexpected compare for ${tag}`);
  return ahead[tag];
};

const pending = await pendingReleases(releases, [], aheadBy);
assert.deepEqual(
  pending.map((item) => [item.release.tag_name, item.aheadBy, item.existing]),
  [
    ["v0.86.0.1-mobile.3.6.1", 4, undefined],
    ["v0.88.0.1-mobile.3.7.0", 9, undefined],
  ],
);
// Stops at the first covered release; drafts and prereleases are never compared.
assert.deepEqual(asked, ["v0.88.0.1-mobile.3.7.0", "v0.86.0.1-mobile.3.6.1", "v0.85.0.3-mobile.3.6.0"]);

const issues = [
  { number: 7, title: "上游同步：example/parent 已发布 v0.88.0.1-mobile.3.7.0（当前基线 v0.87.0-mobile.3.6.0）" },
  { number: 8, title: "unrelated", body: "https://github.com/example/parent/releases/tag/v0.86.0.1-mobile.3.6.1" },
  { number: 9, title: "v0.86.0.1-mobile.3.6.1 as a pull request", pull_request: {} },
];
const deduped = await pendingReleases(releases, issues, aheadBy);
assert.deepEqual(
  deduped.map((item) => [item.release.tag_name, item.existing?.number]),
  [
    ["v0.86.0.1-mobile.3.6.1", 8],
    ["v0.88.0.1-mobile.3.7.0", 7],
  ],
);

assert.deepEqual(await pendingReleases([releases[0]], [], aheadBy), []);
console.log("upstream fork release monitor tests passed");
