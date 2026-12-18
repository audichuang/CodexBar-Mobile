#!/usr/bin/env node

// Opens upstream-sync issues for releases of this fork's GitHub parent repository, the second
// base source next to steipete (FORK.md "Upstream sync by rebase"). A release counts as new
// when the compare API finds commits in its tag that are not on the fork branch, so a base
// built from a newer steipete version does not hide it.

import fs from "node:fs/promises";
import process from "node:process";
import { pathToFileURL } from "node:url";

import { buildIssueBody } from "../upstream-release-monitor.mjs";

const repo = process.env.GITHUB_REPOSITORY || "audichuang/CodexBar-Mobile";
const forkBranch = "mobile-dev";
const apply = process.argv.includes("--apply") && !process.argv.includes("--dry-run");
const token = process.env.GITHUB_TOKEN || process.env.GH_TOKEN || "";

const entryPoint = process.argv[1] ? pathToFileURL(process.argv[1]).href : "";
if (import.meta.url === entryPoint) {
  main().catch((error) => {
    console.error(error instanceof Error ? error.message : String(error));
    process.exit(1);
  });
}

async function main() {
  if (apply && !token) {
    throw new Error("GITHUB_TOKEN or GH_TOKEN is required when using --apply");
  }
  const parent = (await request("GET", `/repos/${repo}`)).parent?.full_name;
  if (!parent) {
    throw new Error(`${repo} has no parent repository`);
  }
  const [parentOwner, parentName] = parent.split("/");
  const versionEnv = await fs.readFile("version.env", "utf8");
  const field = (key) => new RegExp(`^${key}=(.*)$`, "m").exec(versionEnv)?.[1]?.trim();
  const baseline = `v${field("MARKETING_VERSION")}-mobile.${field("MOBILE_VERSION")}`;
  console.log(`Fork parent: ${parent}; comparing its releases with ${repo}@${forkBranch} (${baseline})`);

  const releases = await request("GET", `/repos/${parent}/releases?per_page=30`);
  // shortcut: reads the first 100 upstream-sync issues only; paginate once the label has more.
  const issues = await request("GET", `/repos/${repo}/issues?state=all&labels=upstream-sync&per_page=100`);
  const pending = await pendingReleases(releases, issues, async (tag) => {
    const comparison = await request(
      "GET",
      `/repos/${repo}/compare/${forkBranch}...${parentOwner}:${parentName}:${encodeURIComponent(tag)}`,
    );
    return comparison.ahead_by;
  });

  for (const { release, existing, aheadBy } of pending) {
    if (existing) {
      console.log(`Issue already exists for ${release.tag_name}: #${existing.number}`);
      continue;
    }
    console.log(`${release.tag_name} has ${aheadBy} commit(s) not on ${forkBranch}`);
    const body = await buildIssueBody({ release, baseline, syncDate: field("UPSTREAM_SYNC_DATE") || "unknown", upstream: parent, issueRepo: repo });
    const note = `> [!NOTE]\n> 这是 fork 父仓库 ${parent} 的 release，有 ${aheadBy} 个 commit 不在 \`${forkBranch}\`。基线取自 \`version.env\` 的 MARKETING_VERSION／MOBILE_VERSION；下方提到 \`UPSTREAM_VERSION\` 的步骤沿用 steipete 模板，同步做法以 FORK.md「Upstream sync by rebase」为准。\n\n`;
    const payload = {
      title: `上游同步：${parent} 已发布 ${release.tag_name}（当前基线 ${baseline}）`,
      body: note + body,
      labels: ["upstream-sync"],
    };
    if (!apply) {
      console.log(`Would create issue: ${payload.title}`);
      continue;
    }
    const created = await request("POST", `/repos/${repo}/issues`, payload);
    console.log(`Created #${created.number}: ${created.html_url}`);
  }
  if (pending.length === 0) {
    console.log("No new fork parent releases detected.");
  }
}

// Walks published releases newest first and stops at the first one whose commits are all on the
// fork branch: older releases are its ancestors.
export async function pendingReleases(releases, issues, aheadByForTag) {
  const published = releases
    .filter((release) => !release.draft && !release.prerelease)
    .sort((left, right) => String(right.published_at).localeCompare(String(left.published_at)));
  const pending = [];
  for (const release of published) {
    const aheadBy = await aheadByForTag(release.tag_name);
    if (aheadBy === 0) {
      break;
    }
    const existing = issues.find((issue) => {
      return (
        !issue.pull_request &&
        (issue.title.includes(release.tag_name) || issue.body?.includes(`/releases/tag/${release.tag_name}`))
      );
    });
    pending.push({ release, existing, aheadBy });
  }
  return pending.reverse();
}

async function request(method, path, body) {
  const headers = { Accept: "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28" };
  if (token) {
    headers.Authorization = `Bearer ${token}`;
  }
  const response = await fetch(`https://api.github.com${path}`, {
    method,
    headers,
    body: body ? JSON.stringify(body) : undefined,
  });
  if (!response.ok) {
    throw new Error(`${method} ${path} failed: ${response.status} ${(await response.text()).slice(0, 500)}`);
  }
  return response.json();
}
