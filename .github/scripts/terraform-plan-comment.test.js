'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const postPlanComment = require('./terraform-plan-comment');
const { redactPlan, summarizePlan, buildCommentBody, commentMarker } = postPlanComment;

test('redactPlan masks AWS account IDs in bucket names, ARNs, and sensitive values', () => {
  const raw = [
    '\x1b[32m+ bucket = "korus-deploy-123456789012-ap-southeast-2"\x1b[0m',
    '+ arn    = "arn:aws:iam::123456789012:role/korus-infra-plan"',
    '+ other  = "arn:aws:s3:::other" and "arn:aws:kms:ap-southeast-2:987654321098:key/abc"',
    '+ email  = "ops@example.com"',
  ].join('\n');

  const masked = redactPlan(raw, {
    accountId: '123456789012',
    sensitiveValues: ['ops@example.com'],
  });

  assert.equal(masked.includes('123456789012'), false);
  assert.equal(masked.includes('987654321098'), false);
  assert.equal(masked.includes('ops@example.com'), false);
  assert.equal(masked.includes('\x1b['), false);
  assert.match(masked, /korus-deploy-<AWS_ACCOUNT_ID>-ap-southeast-2/);
  assert.match(masked, /arn:aws:iam::<AWS_ACCOUNT_ID>:role\/korus-infra-plan/);
  assert.match(masked, /arn:aws:kms:ap-southeast-2:<AWS_ACCOUNT_ID>:key\/abc/);
  assert.match(masked, /email  = "<REDACTED>"/);
});

test('summarizePlan distinguishes no changes, additive changes, destructive changes, and errors', () => {
  assert.equal(summarizePlan('No changes.', 0).status, 'no_changes');

  const addOnly = summarizePlan('Plan: 5 to add, 0 to change, 0 to destroy.', 2);
  assert.equal(addOnly.status, 'changes');
  assert.equal(addOnly.hasDestructive, false);
  assert.equal(addOnly.add, 5);

  const destructive = summarizePlan(
    '# aws_iam_role.ci["infra-plan"] must be replaced\nPlan: 1 to add, 0 to change, 1 to destroy.',
    2,
  );
  assert.equal(destructive.status, 'changes');
  assert.equal(destructive.hasDestructive, true);
  assert.equal(destructive.destroy, 1);
  assert.equal(destructive.replacements, 1);

  const failed = summarizePlan('Error: AccessDenied', 1);
  assert.equal(failed.status, 'error');
});

test('buildCommentBody flags destructive plans and truncates oversized output below GitHub limit', () => {
  const huge = `${'x'.repeat(70000)}\n# aws_s3_bucket.main must be replaced\nPlan: 1 to add, 0 to change, 1 to destroy.`;
  const body = buildCommentBody({
    planDir: 'shared',
    exitCode: 2,
    rawOutput: huge,
    accountId: '123456789012',
    commitSha: 'abcdef1234567',
    runUrl: 'https://github.com/korus-org/korus-infra/actions/runs/1',
  });

  assert.ok(body.length < 65536, `body too long: ${body.length}`);
  assert.ok(body.includes(commentMarker('shared')));
  assert.ok(body.includes('[!WARNING]'));
  assert.ok(body.includes('Plan: 1 to add, 0 to change, 1 to destroy'));
  assert.ok(body.includes('생략됨'));
  assert.ok(body.includes('`abcdef1`'));
});

test('postPlanComment updates existing comment for the same directory instead of duplicating', async () => {
  const tmpFile = path.join(os.tmpdir(), `plan-test-${process.pid}.txt`);
  fs.writeFileSync(tmpFile, 'No changes. Your infrastructure matches the configuration.');

  const calls = { created: [], updated: [] };
  const fakeGithub = {
    paginate: async () => [
      { id: 42, body: `${commentMarker('shared')}\nold content` },
    ],
    rest: {
      issues: {
        listComments: () => {},
        createComment: async (args) => calls.created.push(args),
        updateComment: async (args) => calls.updated.push(args),
      },
    },
  };

  const prev = { ...process.env };
  try {
    process.env.PLAN_DIR = 'shared';
    process.env.PLAN_EXIT_CODE = '0';
    process.env.PLAN_FILE = tmpFile;
    process.env.AWS_ACCOUNT_ID = '123456789012';
    process.env.WORKFLOW_RUN_URL = 'https://example.com/run/1';

    await postPlanComment({
      github: fakeGithub,
      context: {
        repo: { owner: 'korus-org', repo: 'korus-infra' },
        payload: { pull_request: { number: 99, head: { sha: '1234567890' } } },
      },
      core: { info: () => {} },
    });

    assert.equal(calls.created.length, 0);
    assert.equal(calls.updated.length, 1);
    assert.equal(calls.updated[0].comment_id, 42);
    assert.match(calls.updated[0].body, /변경 없음/);
  } finally {
    fs.rmSync(tmpFile, { force: true });
    for (const k of ['PLAN_DIR', 'PLAN_EXIT_CODE', 'PLAN_FILE', 'AWS_ACCOUNT_ID', 'WORKFLOW_RUN_URL']) {
      if (prev[k] === undefined) delete process.env[k];
      else process.env[k] = prev[k];
    }
  }
});
