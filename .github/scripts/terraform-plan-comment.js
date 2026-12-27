// PR의 Terraform plan 결과를 마스킹·요약해 댓글로 남기거나 갱신합니다. (INFRA-005)
//
// 공개 저장소 PR에 AWS 계정 ID나 민감 값이 노출되지 않도록 댓글 작성 전에 반드시 가립니다.
// 디렉터리별 HTML 마커(<!-- terraform-plan:<dir> -->)로 기존 댓글을 찾아 덮어씁니다.
'use strict';

const fs = require('node:fs');

const MAX_PLAN_CHARS = 55000;
const HEAD_CHARS = 40000;
const TAIL_CHARS = 14000;
const ANSI_PATTERN = /\x1b\[[0-9;]*m/g;
const ARN_ACCOUNT_PATTERN = /(arn:aws[a-z-]*:[a-z0-9-]+:[a-z0-9-]*:)(\d{12})(:)/g;

function escapeRegex(value) {
  return value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

function redactPlan(text, { accountId = '', sensitiveValues = [] } = {}) {
  let out = String(text || '').replace(ANSI_PATTERN, '');

  const trimmedAccountId = String(accountId || '').trim();
  if (/^\d{12}$/.test(trimmedAccountId)) {
    out = out.split(trimmedAccountId).join('<AWS_ACCOUNT_ID>');
  }

  out = out.replace(ARN_ACCOUNT_PATTERN, '$1<AWS_ACCOUNT_ID>$3');

  const secrets = [...new Set(sensitiveValues.map((v) => String(v || '').trim()).filter((v) => v.length >= 3))]
    .sort((a, b) => b.length - a.length);

  for (const secret of secrets) {
    out = out.replace(new RegExp(escapeRegex(secret), 'g'), '<REDACTED>');
  }

  return out;
}

function summarizePlan(redactedText, exitCode) {
  const code = Number(exitCode);
  const text = String(redactedText || '');
  const planMatch = /Plan:\s+(\d+)\s+to add,\s+(\d+)\s+to change,\s+(\d+)\s+to destroy\./.exec(text);
  const replacements = (text.match(/must be replaced/g) || []).length;

  if (code === 0) {
    return {
      status: 'no_changes',
      icon: '✅',
      headline: '변경 없음 (No changes)',
      hasDestructive: false,
      add: 0,
      change: 0,
      destroy: 0,
      replacements: 0,
    };
  }

  if (code === 2) {
    const add = planMatch ? Number(planMatch[1]) : 0;
    const change = planMatch ? Number(planMatch[2]) : 0;
    const destroy = planMatch ? Number(planMatch[3]) : 0;
    const hasDestructive = destroy > 0 || replacements > 0;
    const base = planMatch
      ? `Plan: ${add} to add, ${change} to change, ${destroy} to destroy`
      : '변경 사항 있음';
    const headline = replacements > 0 ? `${base} (교체 ${replacements}건)` : base;
    return {
      status: 'changes',
      icon: hasDestructive ? '⚠️' : '📝',
      headline,
      hasDestructive,
      add,
      change,
      destroy,
      replacements,
    };
  }

  return {
    status: 'error',
    icon: '❌',
    headline: `Plan 실행 실패 (exit code ${Number.isNaN(code) ? exitCode : code})`,
    hasDestructive: false,
    add: 0,
    change: 0,
    destroy: 0,
    replacements: 0,
  };
}

function truncatePlan(text, maxChars = MAX_PLAN_CHARS) {
  if (text.length <= maxChars) return text;
  const head = text.slice(0, HEAD_CHARS);
  const tail = text.slice(-TAIL_CHARS);
  return `${head}\n\n... (출력이 길어 일부 생략됨 — 전체 내용은 Actions 로그 확인) ...\n\n${tail}`;
}

function sanitizeCodeFence(text) {
  return text.replace(/````/g, '` ` ` `');
}

function commentMarker(planDir) {
  return `<!-- terraform-plan:${planDir} -->`;
}

function buildCommentBody({
  planDir,
  exitCode,
  rawOutput,
  accountId = '',
  sensitiveValues = [],
  commitSha = '',
  runUrl = '',
}) {
  const redacted = redactPlan(rawOutput, { accountId, sensitiveValues });
  const summary = summarizePlan(redacted, exitCode);
  const displayed = sanitizeCodeFence(truncatePlan(redacted.trim() || '(출력 없음)'));
  const shortSha = commitSha ? `\`${commitSha.slice(0, 7)}\`` : '';
  const runLink = runUrl ? `[Actions 로그](${runUrl})` : '';
  const meta = [shortSha, runLink].filter(Boolean).join(' · ');

  const lines = [
    commentMarker(planDir),
    `### ${summary.icon} Terraform Plan (\`${planDir}/\`)`,
    '',
    `**결과:** ${summary.headline}${meta ? ` (${meta})` : ''}`,
  ];

  if (summary.hasDestructive) {
    lines.push(
      '',
      '> [!WARNING]',
      '> 리소스 삭제 또는 교체가 포함돼 있습니다. 의도한 변경인지 확인하고 PR 본문에 영향 범위와 롤백 방법을 적어 주세요.',
    );
  }

  lines.push(
    '',
    `<details${summary.status === 'error' || summary.hasDestructive ? ' open' : ''}>`,
    '<summary>상세 plan 보기 (AWS 계정 ID 마스킹됨)</summary>',
    '',
    '````hcl',
    displayed,
    '````',
    '',
    '</details>',
  );

  return lines.join('\n');
}

async function postPlanComment({ github, context, core }) {
  const planDir = process.env.PLAN_DIR || 'shared';
  const exitCode = process.env.PLAN_EXIT_CODE ?? '1';
  const planFile = process.env.PLAN_FILE || '';
  const accountId = process.env.AWS_ACCOUNT_ID || '';
  const sensitiveValues = (process.env.REDACT_VALUES || '')
    .split('\n')
    .map((v) => v.trim())
    .filter(Boolean);
  const runUrl = process.env.WORKFLOW_RUN_URL || '';
  const commitSha = (context.payload.pull_request && context.payload.pull_request.head && context.payload.pull_request.head.sha)
    || context.sha
    || '';

  const rawOutput = planFile && fs.existsSync(planFile) ? fs.readFileSync(planFile, 'utf8') : '';
  const body = buildCommentBody({
    planDir,
    exitCode,
    rawOutput,
    accountId,
    sensitiveValues,
    commitSha,
    runUrl,
  });

  if (core && core.summary) {
    await core.summary.addRaw(body).addEOL().write();
  }

  const issueNumber = context.payload.pull_request && context.payload.pull_request.number;
  if (!issueNumber) {
    if (core) core.info('PR 컨텍스트가 없어 댓글 작성을 건너뜁니다.');
    return;
  }

  const marker = commentMarker(planDir);
  const comments = await github.paginate(github.rest.issues.listComments, {
    ...context.repo,
    issue_number: issueNumber,
    per_page: 100,
  });
  const existing = comments.find((c) => c.body && c.body.includes(marker));

  if (existing) {
    await github.rest.issues.updateComment({
      ...context.repo,
      comment_id: existing.id,
      body,
    });
    if (core) core.info(`PR #${issueNumber}의 ${planDir}/ plan 댓글(#${existing.id})을 갱신했습니다.`);
  } else {
    await github.rest.issues.createComment({
      ...context.repo,
      issue_number: issueNumber,
      body,
    });
    if (core) core.info(`PR #${issueNumber}에 ${planDir}/ plan 댓글을 남겼습니다.`);
  }
}

module.exports = postPlanComment;
module.exports.redactPlan = redactPlan;
module.exports.summarizePlan = summarizePlan;
module.exports.truncatePlan = truncatePlan;
module.exports.buildCommentBody = buildCommentBody;
module.exports.commentMarker = commentMarker;
