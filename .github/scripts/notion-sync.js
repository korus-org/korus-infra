// GitHub 이슈/PR 상태를 Notion 데이터베이스("GitHub 이슈 · PR")에 동기화합니다.
// .github/workflows/notion-sync.yml 에서 actions/github-script로 실행됩니다.
//
// 매번 GitHub의 "현재 상태"를 다시 읽어서 계산하므로, 같은 항목이 여러 번 동기화돼도 결과는 같습니다.
//
// 이슈와 PR 연결 ("작업 PR")
//   - PR의 작업 브랜치 이름이 type/이슈번호-설명 이면 그 이슈의 작업 PR입니다. (예: feat/12-chat-api → #12)
//   - 기본 브랜치(main)로 가는 PR 본문의 Closes #번호 도 연결로 봅니다.
//   - 릴리스 PR(develop → main)은 작업 PR이 아니며, PR 행으로 따로 표시됩니다.
//
// 상태 규칙
//   이슈
//     닫힘(완료)                               → 완료
//     닫힘(Not planned, 중복)                  → 취소
//     작업 PR이 기본 브랜치(main)에 머지됨     → 완료     (머지 직후 이슈가 닫히기 전 잠깐의 틈 대비)
//     작업 PR이 리뷰 가능 상태                 → 리뷰 중
//     작업 PR이 Draft                          → 진행 중
//     작업 PR이 develop 등 다른 브랜치에 머지됨 → 배포 대기 (릴리스 PR이 main에 머지돼 이슈가 닫히면 완료)
//     작업 브랜치가 있음                       → 진행 중
//     그 외                                    → 할 일
//   이슈와 연결되지 않은 PR, 릴리스 PR (PR 행이 따로 생김)
//     머지 → 완료 / 닫힘 → 취소 / Draft → 진행 중 / 그 외 → 리뷰 중
//
// 페이지 본문
//   이슈 행: 이슈 내용 + 작업 PR의 작업 내용·검증 요약 / PR 행: PR 요약
//   본문은 GitHub 내용으로 통째로 덮어씁니다. 바뀌었을 때만 다시 쓰도록 "본문 해시" 속성에 해시를 저장합니다.
//
// 제목
//   이슈·PR 모두 "type: 요약" 형식으로 표시합니다. 예전 형식 "[Feat] 요약"은 "feat: 요약"으로 바꿔 보여줍니다.

'use strict';

const crypto = require('crypto');

const NOTION_API = 'https://api.notion.com/v1';
const NOTION_VERSION = '2025-09-03';

// 릴리스 PR의 출발 브랜치 (develop → main)
const RELEASE_BRANCH = 'develop';

// Notion 데이터베이스의 속성 이름
const P = {
  title: '제목',
  status: '상태',
  repo: '레포',
  kind: '종류',
  labels: '라벨',
  assignees: '담당자',
  number: '번호',
  url: 'GitHub',
  linkedPr: '연결된 PR',
  createdAt: '생성일',
  closedAt: '완료일',
  contentHash: '본문 해시',
};

// feat/12-chat-api → 12
const BRANCH_ISSUE_RE = /^[a-z]+\/(\d+)-/i;

// 페이지 본문 한도 (Notion API: 블록 children 100개, 텍스트 2000자)
const MAX_CHILD_BLOCKS = 90;
const MAX_TEXT = 2000;
const MAX_WORK_PRS_IN_PAGE = 3;

// 다른 실행과 같은 페이지를 동시에 고쳤을 때 다시 시도하는 횟수
const MAX_CONFLICT_ATTEMPTS = 4;

const PR_FIELDS = 'number title body url state isDraft headRefName baseRefName updatedAt author { login }';

const ISSUE_QUERY = `
  query ($owner: String!, $repo: String!, $number: Int!) {
    repository(owner: $owner, name: $repo) {
      defaultBranchRef { name }
      issue(number: $number) {
        number title body url state stateReason createdAt closedAt
        assignees(first: 20) { nodes { login } }
        labels(first: 20) { nodes { name } }
        closedByPullRequestsReferences(first: 20, includeClosedPrs: true) {
          nodes { ${PR_FIELDS} }
        }
      }
      refs(refPrefix: "refs/heads/", first: 100) { nodes { name } }
    }
  }`;

const PR_LIST_QUERY = `
  query ($owner: String!, $repo: String!, $after: String) {
    repository(owner: $owner, name: $repo) {
      pullRequests(first: 100, after: $after, orderBy: { field: CREATED_AT, direction: DESC }) {
        pageInfo { hasNextPage endCursor }
        nodes { ${PR_FIELDS} }
      }
    }
  }`;

const PR_QUERY = `
  query ($owner: String!, $repo: String!, $number: Int!) {
    repository(owner: $owner, name: $repo) {
      pullRequest(number: $number) {
        number title body url state isDraft headRefName baseRefName createdAt closedAt
        author { login }
        assignees(first: 20) { nodes { login } }
        labels(first: 20) { nodes { name } }
        closingIssuesReferences(first: 20) {
          nodes { number repository { name owner { login } } }
        }
      }
    }
  }`;

// ---------------------------------------------------------------------------
// 상태 계산
// ---------------------------------------------------------------------------

function branchIssueNumber(branchName) {
  const match = BRANCH_ISSUE_RE.exec(branchName || '');
  return match ? Number(match[1]) : null;
}

function isReleasePr(pr) {
  return pr.headRefName === RELEASE_BRANCH;
}

// 이슈의 작업 PR = 닫기 키워드로 연결된 PR + 브랜치 이름에 이슈 번호가 있는 같은 레포 PR (릴리스 PR 제외)
function collectWorkPrs(issueNumber, keywordLinkedPrs, repoPrs) {
  const byUrl = new Map();
  for (const pr of keywordLinkedPrs) byUrl.set(pr.url, pr);
  for (const pr of repoPrs) {
    if (branchIssueNumber(pr.headRefName) === issueNumber) byUrl.set(pr.url, pr);
  }
  return [...byUrl.values()].filter((pr) => !isReleasePr(pr));
}

function issueStatus({ issue, workPrs, branchNames, defaultBranch }) {
  if (issue.state === 'CLOSED') {
    return ['NOT_PLANNED', 'DUPLICATE'].includes(issue.stateReason) ? '취소' : '완료';
  }
  // 다시 열린 이슈는 예전에 머지된 PR을 무시합니다.
  const merged = issue.stateReason === 'REOPENED' ? [] : workPrs.filter((pr) => pr.state === 'MERGED');
  if (merged.some((pr) => pr.baseRefName === defaultBranch)) return '완료';
  const openPrs = workPrs.filter((pr) => pr.state === 'OPEN');
  if (openPrs.some((pr) => !pr.isDraft)) return '리뷰 중';
  if (openPrs.length > 0) return '진행 중';
  if (merged.length > 0) return '배포 대기';
  if (branchNames.some((name) => branchIssueNumber(name) === issue.number)) return '진행 중';
  return '할 일';
}

function pullStatus(pr) {
  if (pr.state === 'MERGED') return '완료';
  if (pr.state === 'CLOSED') return '취소';
  return pr.isDraft ? '진행 중' : '리뷰 중';
}

// 열린 PR → 머지된 PR → 닫힌 PR 순서, 같은 상태면 최근 것
// 이슈에 담당자가 없으면 작업 PR을 연 사람을 담당자로 보여줍니다. (닫힌 PR 제외)
function issueAssignees(issue, workPrs) {
  const assigned = issue.assignees.nodes.map((a) => a.login);
  if (assigned.length > 0) return assigned;
  const authors = workPrs.filter((pr) => pr.state !== 'CLOSED' && pr.author).map((pr) => pr.author.login);
  return [...new Set(authors)];
}

function sortPrs(prs) {
  const rank = { OPEN: 0, MERGED: 1, CLOSED: 2 };
  return [...prs].sort(
    (a, b) => rank[a.state] - rank[b.state] || b.updatedAt.localeCompare(a.updatedAt),
  );
}

// ---------------------------------------------------------------------------
// 제목, 날짜
// ---------------------------------------------------------------------------

const TITLE_TYPES = {
  bug: 'fix', fix: 'fix', feat: 'feat', feature: 'feat', refactor: 'refactor',
  chore: 'chore', docs: 'docs', ci: 'ci', test: 'test',
};

// "[Feat] 요약" → "feat: 요약" (이미 "type: 요약"이면 그대로)
function normalizeTitle(title) {
  const match = /^\s*\[([A-Za-z]+)\]\s*(.*)$/.exec(title || '');
  const type = match && TITLE_TYPES[match[1].toLowerCase()];
  return type ? `${type}: ${match[2].trim()}` : (title || '').trim();
}

// GitHub의 UTC 시각을 한국 날짜(YYYY-MM-DD)로
function kstDate(iso) {
  return new Date(new Date(iso).getTime() + 9 * 60 * 60 * 1000).toISOString().slice(0, 10);
}

// ---------------------------------------------------------------------------
// 마크다운 → Notion 블록 (이슈 양식, PR 템플릿에서 쓰는 문법만 처리)
// ---------------------------------------------------------------------------

function stripComments(markdown) {
  return (markdown || '').replace(/<!--[\s\S]*?-->/g, '').replace(/\r\n/g, '\n');
}

// 이슈 양식에서 비워 둔 항목("_No response_") 제거
function dropEmptySections(markdown) {
  return markdown.replace(/^#{1,6} [^\n]*\n\s*_No response_[ \t]*$/gm, '');
}

function pushText(out, content, annotations, link) {
  for (let i = 0; i < content.length; i += MAX_TEXT) {
    const item = { type: 'text', text: { content: content.slice(i, i + MAX_TEXT) } };
    if (link) item.text.link = { url: link };
    if (annotations) item.annotations = annotations;
    out.push(item);
  }
}

// **굵게**, `코드`, [링크](https://...) 정도만 서식으로 바꿉니다.
function richText(text) {
  const clean = text.replace(/\\([\\`*_{}[\]()#+\-.!|>~])/g, '$1');
  const out = [];
  const re = /\*\*([^*]+)\*\*|`([^`]+)`|\[([^\]]+)\]\((https?:\/\/[^)\s]+)\)/g;
  let last = 0;
  let match;
  while ((match = re.exec(clean))) {
    if (match.index > last) pushText(out, clean.slice(last, match.index));
    if (match[1] !== undefined) pushText(out, match[1], { bold: true });
    else if (match[2] !== undefined) pushText(out, match[2], { code: true });
    else pushText(out, match[3], null, match[4]);
    last = re.lastIndex;
  }
  if (last < clean.length) pushText(out, clean.slice(last));
  return out.slice(0, 100);
}

function textBlock(type, text, extra) {
  return { object: 'block', type, [type]: { rich_text: richText(text), ...extra } };
}

function codeBlock(code) {
  const rich = [];
  pushText(rich, code || ' ');
  return { object: 'block', type: 'code', code: { rich_text: rich.slice(0, 100), language: 'plain text' } };
}

function markdownToBlocks(markdown) {
  const lines = stripComments(markdown).split('\n');
  const blocks = [];
  let paragraph = [];
  const flush = () => {
    if (paragraph.length > 0) blocks.push(textBlock('paragraph', paragraph.join('\n')));
    paragraph = [];
  };

  for (let i = 0; i < lines.length; i += 1) {
    const line = lines[i].trim();
    let m;

    const fence = /^(`{3,}|~{3,})/.exec(line);
    if (fence) {
      flush();
      const code = [];
      for (i += 1; i < lines.length && !lines[i].trim().startsWith(fence[1]); i += 1) code.push(lines[i]);
      blocks.push(codeBlock(code.join('\n')));
      continue;
    }
    if (!line) { flush(); continue; }
    if (line === '_No response_') continue;

    if ((m = /^#{1,6}\s+(.*)$/.exec(line))) { flush(); blocks.push(textBlock('heading_3', m[1])); continue; }
    if ((m = /^[-*+]\s+\[([ xX])\]\s*(.*)$/.exec(line))) {
      flush();
      blocks.push(textBlock('to_do', m[2], { checked: m[1] !== ' ' }));
      continue;
    }
    if ((m = /^[-*+]\s+(.*)$/.exec(line))) { flush(); blocks.push(textBlock('bulleted_list_item', m[1])); continue; }
    if ((m = /^\d+[.)]\s+(.*)$/.exec(line))) { flush(); blocks.push(textBlock('numbered_list_item', m[1])); continue; }
    if ((m = /^>\s?(.*)$/.exec(line))) { flush(); blocks.push(textBlock('quote', m[1])); continue; }
    if (/^\|.*\|$/.test(line)) {
      // 표는 한 행씩 글머리 기호로 (구분선 행과 빈 행은 건너뜀)
      flush();
      if (/^\|[\s:|-]+\|$/.test(line)) continue;
      const cells = line.slice(1, -1).split('|').map((cell) => cell.trim()).filter(Boolean);
      if (cells.length > 0) blocks.push(textBlock('bulleted_list_item', cells.join(' · ')));
      continue;
    }
    if (/^(-{3,}|\*{3,}|_{3,})$/.test(line)) { flush(); blocks.push({ object: 'block', type: 'divider', divider: {} }); continue; }
    paragraph.push(line);
  }
  flush();
  return blocks;
}

// PR 템플릿 본문에서 "작업 내용", "검증" 부분과 체크한 변경 유형만 추립니다.
function summarizePrBody(body) {
  const markdown = stripComments(body);
  const sections = [];
  let current = { heading: null, lines: [] };
  for (const line of markdown.split('\n')) {
    const m = /^#{1,2}\s+(.*)$/.exec(line);
    if (m) {
      sections.push(current);
      current = { heading: m[1].trim(), lines: [] };
    } else {
      current.lines.push(line);
    }
  }
  sections.push(current);

  if (!sections.some((s) => s.heading && /작업 내용/.test(s.heading))) return markdown.trim();

  const out = [];
  const typeSection = sections.find((s) => s.heading && /변경 유형/.test(s.heading));
  const checkedTypes = typeSection
    ? typeSection.lines.filter((l) => /^\s*[-*]\s+\[[xX]\]/.test(l)).map((l) => l.replace(/^\s*[-*]\s+\[[xX]\]\s*/, '').trim())
    : [];
  if (checkedTypes.length > 0) out.push(`**변경 유형**: ${checkedTypes.join(', ')}`);
  for (const section of sections) {
    if (!section.heading || !/작업 내용|검증/.test(section.heading)) continue;
    const content = section.lines.join('\n').trim();
    if (content && content !== '-') out.push(`### ${section.heading}\n${content}`);
  }
  return out.join('\n\n');
}

function callout(emoji, color, title, children) {
  const limited = children.length > MAX_CHILD_BLOCKS
    ? [...children.slice(0, MAX_CHILD_BLOCKS), textBlock('paragraph', '… 내용이 길어 생략했어요. GitHub에서 전체 내용을 확인하세요.')]
    : children;
  return {
    object: 'block',
    type: 'callout',
    callout: {
      rich_text: richText(title),
      icon: { type: 'emoji', emoji },
      color,
      children: limited.length > 0 ? limited : [textBlock('paragraph', '(내용 없음)')],
    },
  };
}

function prStateLabel(pr) {
  if (pr.state === 'MERGED') return `머지됨 → ${pr.baseRefName}`;
  if (pr.state === 'CLOSED') return '닫힘';
  return pr.isDraft ? '작업 중 (Draft)' : '리뷰 중';
}

const SYNC_NOTE = '🤖 GitHub에서 자동으로 가져온 내용이에요. 여기서 고치면 다음 동기화 때 덮어써져요. 수정은 GitHub에서 해 주세요.';

function syncNoteBlock() {
  const block = textBlock('paragraph', SYNC_NOTE);
  block.paragraph.color = 'gray';
  return block;
}

function prCallout(pr) {
  return callout(
    '🔀',
    'blue_background',
    `PR #${pr.number} · ${normalizeTitle(pr.title)} · ${prStateLabel(pr)}`,
    markdownToBlocks(summarizePrBody(pr.body)),
  );
}

function issuePageContent(issue, workPrs) {
  return [
    syncNoteBlock(),
    callout('📌', 'gray_background', '이슈 내용 — 어떤 작업인가요?', markdownToBlocks(dropEmptySections(stripComments(issue.body)))),
    ...sortPrs(workPrs).slice(0, MAX_WORK_PRS_IN_PAGE).map(prCallout),
  ];
}

function pullPageContent(pr) {
  return [syncNoteBlock(), prCallout(pr)];
}

function contentHash(blocks) {
  return crypto.createHash('sha256').update(JSON.stringify(blocks)).digest('hex').slice(0, 16);
}

// ---------------------------------------------------------------------------
// Notion
// ---------------------------------------------------------------------------

function buildProperties(item) {
  // Notion 선택 옵션 이름에는 쉼표를 쓸 수 없습니다.
  const options = (names) =>
    [...new Set(names)].map((name) => ({ name: name.replace(/,/g, ' ').slice(0, 100) }));
  return {
    [P.title]: { title: [{ type: 'text', text: { content: normalizeTitle(item.title).slice(0, 2000) } }] },
    [P.status]: { status: { name: item.status } },
    [P.repo]: { select: { name: item.repo } },
    [P.kind]: { select: { name: item.kind } },
    [P.labels]: { multi_select: options(item.labels) },
    [P.assignees]: { multi_select: options(item.assignees) },
    [P.number]: { number: item.number },
    [P.url]: { url: item.url },
    [P.linkedPr]: { url: item.linkedPr || null },
    [P.createdAt]: { date: { start: kstDate(item.createdAt) } },
    [P.closedAt]: item.closedAt ? { date: { start: kstDate(item.closedAt) } } : { date: null },
  };
}

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function createNotionClient(token, dataSourceId) {
  async function request(method, path, body) {
    for (let attempt = 1; ; attempt += 1) {
      const res = await fetch(`${NOTION_API}${path}`, {
        method,
        headers: {
          Authorization: `Bearer ${token}`,
          'Notion-Version': NOTION_VERSION,
          'Content-Type': 'application/json',
        },
        body: body ? JSON.stringify(body) : undefined,
      });
      if (res.ok) return res.json();

      const retryable = res.status === 429 || res.status === 409 || res.status >= 500;
      if (!retryable || attempt >= 5) {
        const text = await res.text();
        const error = new Error(`Notion API ${method} ${path} 실패 (${res.status}): ${text}`);
        // 지우려는 블록이 이미 지워졌다면 다른 실행이 같은 페이지를 고치는 중입니다.
        error.conflict = method === 'DELETE' && res.status === 400 && text.includes('archived');
        throw error;
      }
      const retryAfter = Number(res.headers.get('retry-after'));
      await sleep((retryAfter > 0 ? retryAfter : 2 ** attempt) * 1000);
    }
  }

  // 레포 + 번호로 행 찾기 (같은 레포 안에서 이슈와 PR 번호는 겹치지 않음)
  async function find(repo, number) {
    const res = await request('POST', `/data_sources/${dataSourceId}/query`, {
      filter: {
        and: [
          { property: P.repo, select: { equals: repo } },
          { property: P.number, number: { equals: number } },
        ],
      },
      sorts: [{ timestamp: 'created_time', direction: 'ascending' }],
    });
    return res.results;
  }

  async function trash(pageId) {
    await request('PATCH', `/pages/${pageId}`, { in_trash: true });
  }

  async function listChildIds(pageId) {
    const ids = [];
    let cursor = null;
    do {
      const query = `page_size=100${cursor ? `&start_cursor=${cursor}` : ''}`;
      const res = await request('GET', `/blocks/${pageId}/children?${query}`);
      ids.push(...res.results.map((block) => block.id));
      cursor = res.has_more ? res.next_cursor : null;
    } while (cursor);
    return ids;
  }

  async function appendChildren(pageId, blocks) {
    for (let i = 0; i < blocks.length; i += 100) {
      await request('PATCH', `/blocks/${pageId}/children`, { children: blocks.slice(i, i + 100) });
    }
  }

  function storedHash(page) {
    const prop = page.properties && page.properties[P.contentHash];
    return prop && prop.rich_text ? prop.rich_text.map((t) => t.plain_text).join('') : '';
  }

  return {
    // verifyContent: 해시가 같아도 본문 블록 수를 확인해서 어긋나 있으면 다시 씁니다. (전체 동기화 때 사용)
    async upsert(repo, number, properties, content, { verifyContent = false } = {}) {
      const hash = contentHash(content);
      const withHash = { ...properties, [P.contentHash]: { rich_text: [{ type: 'text', text: { content: hash } }] } };
      const [page, ...duplicates] = await find(repo, number);
      // 이벤트가 동시에 들어와 같은 행이 두 번 만들어졌다면 정리
      for (const duplicate of duplicates) await trash(duplicate.id);

      if (!page) {
        await request('POST', '/pages', {
          parent: { type: 'data_source_id', data_source_id: dataSourceId },
          properties: withHash,
          children: content,
        });
        return;
      }

      let rewrite = storedHash(page) !== hash;
      let childIds = null;
      if (rewrite || verifyContent) {
        childIds = await listChildIds(page.id);
        rewrite = rewrite || childIds.length !== content.length;
      }
      if (rewrite) {
        for (const id of childIds) await request('DELETE', `/blocks/${id}`);
        await appendChildren(page.id, content);
      }
      // 본문을 다 쓴 뒤에 해시를 저장해서, 중간에 실패하면 다음 실행 때 다시 씁니다.
      await request('PATCH', `/pages/${page.id}`, { properties: withHash });
    },
    async remove(repo, number) {
      for (const page of await find(repo, number)) await trash(page.id);
    },
  };
}

// ---------------------------------------------------------------------------
// 실행
// ---------------------------------------------------------------------------

module.exports = async ({ github, context, core }) => {
  const token = process.env.NOTION_TOKEN;
  const dataSourceId = process.env.NOTION_DATA_SOURCE_ID;
  if (!token || !dataSourceId) {
    core.notice('NOTION_TOKEN(secret) 또는 NOTION_DATA_SOURCE_ID(variable)가 없어 Notion 동기화를 건너뜁니다.');
    return;
  }

  const notion = createNotionClient(token, dataSourceId);
  const { owner, repo } = context.repo;
  const { eventName, payload } = context;
  const fullSync = eventName === 'workflow_dispatch' || eventName === 'schedule';

  async function graphql(query, variables, label) {
    try {
      return await github.graphql(query, variables);
    } catch (err) {
      core.warning(`${label}을(를) GitHub에서 읽지 못해 건너뜁니다: ${err.message}`);
      return null;
    }
  }

  // 레포의 PR 목록 (한 번 실행 동안 캐시)
  const repoPrsCache = new Map();
  async function listRepoPrs(targetRepo) {
    if (!repoPrsCache.has(targetRepo)) {
      const prs = [];
      let after = null;
      do {
        const data = await graphql(PR_LIST_QUERY, { owner, repo: targetRepo, after }, `${targetRepo} PR 목록`);
        if (!data) break;
        const page = data.repository.pullRequests;
        prs.push(...page.nodes);
        after = page.pageInfo.hasNextPage ? page.pageInfo.endCursor : null;
      } while (after);
      repoPrsCache.set(targetRepo, prs);
    }
    return repoPrsCache.get(targetRepo);
  }

  // 성공하면 true
  async function syncIssue(issueRepo, number) {
    const data = await graphql(ISSUE_QUERY, { owner, repo: issueRepo, number }, `${issueRepo}#${number}`);
    const issue = data && data.repository && data.repository.issue;
    if (!issue) return false;

    const workPrs = collectWorkPrs(
      number,
      issue.closedByPullRequestsReferences.nodes,
      await listRepoPrs(issueRepo),
    );
    const status = issueStatus({
      issue,
      workPrs,
      branchNames: data.repository.refs.nodes.map((ref) => ref.name),
      defaultBranch: data.repository.defaultBranchRef && data.repository.defaultBranchRef.name,
    });
    const [latestPr] = sortPrs(workPrs);
    await notion.upsert(
      issueRepo,
      number,
      buildProperties({
        title: issue.title,
        status,
        repo: issueRepo,
        kind: '이슈',
        labels: issue.labels.nodes.map((l) => l.name),
        assignees: issueAssignees(issue, workPrs),
        number,
        url: issue.url,
        linkedPr: latestPr ? latestPr.url : null,
        createdAt: issue.createdAt,
        closedAt: issue.closedAt,
      }),
      issuePageContent(issue, workPrs),
      { verifyContent: fullSync },
    );
    core.info(`이슈 ${issueRepo}#${number} → ${status}`);
    return true;
  }

  async function syncPull(number) {
    const data = await graphql(PR_QUERY, { owner, repo, number }, `${repo}#${number}`);
    const pr = data && data.repository && data.repository.pullRequest;
    if (!pr) return;

    // 닫기 키워드로 연결된 이슈 (같은 Org 안만)
    const keywordIssues = pr.closingIssuesReferences.nodes
      .filter((issue) => issue.repository.owner.login === owner)
      .map((issue) => ({ repo: issue.repository.name, number: issue.number }));

    if (!isReleasePr(pr)) {
      const branchIssue = branchIssueNumber(pr.headRefName);
      const linked = [...keywordIssues];
      if (branchIssue && !linked.some((i) => i.repo === repo && i.number === branchIssue)) {
        linked.push({ repo, number: branchIssue });
      }
      let synced = false;
      for (const issue of linked) synced = (await syncIssue(issue.repo, issue.number)) || synced;
      if (synced) {
        // 이슈와 연결된 작업 PR은 따로 행을 두지 않고, 이슈 행의 상태와 본문으로 보여줍니다.
        await notion.remove(repo, number);
        return;
      }
    }

    // 이슈와 연결되지 않은 PR, 릴리스 PR → PR 행
    const status = pullStatus(pr);
    const assignees = pr.assignees.nodes.map((a) => a.login);
    await notion.upsert(
      repo,
      number,
      buildProperties({
        title: pr.title,
        status,
        repo,
        kind: 'PR',
        labels: pr.labels.nodes.map((l) => l.name),
        assignees: assignees.length > 0 || !pr.author ? assignees : [pr.author.login],
        number,
        url: pr.url,
        linkedPr: null,
        createdAt: pr.createdAt,
        closedAt: pr.closedAt,
      }),
      pullPageContent(pr),
      { verifyContent: fullSync },
    );
    core.info(`PR ${repo}#${number} → ${status}`);

    // 릴리스 PR에 포함된 이슈도 최신 상태로 맞춥니다. (머지되면 이슈가 닫혀 완료)
    if (isReleasePr(pr)) {
      for (const issue of keywordIssues) await syncIssue(issue.repo, issue.number);
    }
  }

  // PR 병합, 이슈 닫힘, 브랜치 삭제는 거의 동시에 일어나 여러 실행이 같은 페이지를 고칠 수 있습니다.
  // 겹치면 잠시 기다린 뒤 GitHub의 현재 상태부터 다시 읽습니다. 그냥 넘어가면 본문이 두 번 들어갈 수 있습니다.
  async function retryOnConflict(task) {
    for (let attempt = 1; ; attempt += 1) {
      try {
        return await task();
      } catch (err) {
        if (!err.conflict || attempt >= MAX_CONFLICT_ATTEMPTS) throw err;
        core.info('다른 실행이 같은 페이지를 고치고 있어 잠시 뒤 다시 동기화합니다.');
        await sleep((5 + Math.random() * 5) * 1000);
        repoPrsCache.clear();
      }
    }
  }

  async function syncAll() {
    const items = await github.paginate(github.rest.issues.listForRepo, {
      owner,
      repo,
      state: 'all',
      per_page: 100,
    });
    core.info(`전체 동기화: 이슈/PR ${items.length}개`);
    const failed = [];
    for (const item of items) {
      try {
        if (item.pull_request) await retryOnConflict(() => syncPull(item.number));
        else await retryOnConflict(() => syncIssue(repo, item.number));
      } catch (err) {
        failed.push(item.number);
        core.warning(`${repo}#${item.number} 동기화 실패: ${err.message}`);
      }
    }
    if (failed.length > 0) core.setFailed(`동기화하지 못한 항목: ${failed.map((n) => `#${n}`).join(', ')}`);
  }

  switch (eventName) {
    case 'issues':
      if (['deleted', 'transferred'].includes(payload.action)) {
        await notion.remove(repo, payload.issue.number);
        core.info(`이슈 ${repo}#${payload.issue.number} → Notion에서 삭제`);
      } else {
        await retryOnConflict(() => syncIssue(repo, payload.issue.number));
      }
      break;

    case 'pull_request':
      await retryOnConflict(() => syncPull(payload.pull_request.number));
      break;

    case 'create':
    case 'delete': {
      // 작업 브랜치가 생기면 "진행 중", 지워지면 다시 계산
      const number = payload.ref_type === 'branch' ? branchIssueNumber(payload.ref) : null;
      if (number) await retryOnConflict(() => syncIssue(repo, number));
      else core.info(`이슈 번호가 없는 ref라 건너뜁니다: ${payload.ref}`);
      break;
    }

    case 'workflow_dispatch':
    case 'schedule':
      await syncAll();
      break;

    default:
      core.info(`처리하지 않는 이벤트입니다: ${eventName}`);
  }
};

// 테스트용
module.exports._internal = {
  branchIssueNumber,
  isReleasePr,
  collectWorkPrs,
  issueStatus,
  issueAssignees,
  pullStatus,
  normalizeTitle,
  kstDate,
  markdownToBlocks,
  summarizePrBody,
  dropEmptySections,
  issuePageContent,
  pullPageContent,
  contentHash,
  buildProperties,
};
