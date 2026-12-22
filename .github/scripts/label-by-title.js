// 이슈 제목의 type에 맞는 라벨을 붙입니다. (예: "docs: 배포 절차 정리" → docs)
//
// - 이슈를 만들 때와 제목의 type이 바뀔 때만 동작합니다. 사람이 나중에 바꾼 라벨은 그대로 둡니다.
// - 아래 표에 있는 라벨만 교체합니다. hotfix, priority 같은 다른 라벨은 건드리지 않습니다.
// - 표에 없는 type이면 아무것도 하지 않습니다.
const LABEL_BY_TYPE = {
  feat: 'feature',
  fix: 'bug',
  refactor: 'refactor',
  docs: 'docs',
  ci: 'ci',
  test: 'test',
  chore: 'chore',
};
const MANAGED = new Set(Object.values(LABEL_BY_TYPE));

function labelFor(title) {
  const match = /^\s*([a-z]+)\s*(?:\([^)]*\))?\s*!?\s*:/i.exec(title || '');
  const type = match && match[1].toLowerCase();
  return type && Object.hasOwn(LABEL_BY_TYPE, type) ? LABEL_BY_TYPE[type] : null;
}

module.exports = async function labelByTitle({ github, context, core }) {
  const { action, issue, changes } = context.payload;
  const label = labelFor(issue.title);
  if (!label) {
    core.info(`#${issue.number}: 제목에서 type을 찾지 못해 라벨을 바꾸지 않습니다.`);
    return;
  }
  if (action === 'edited') {
    const before = changes && changes.title && changes.title.from;
    if (before === undefined || labelFor(before) === label) {
      core.info(`#${issue.number}: 제목의 type이 그대로라 라벨을 바꾸지 않습니다.`);
      return;
    }
  }

  const target = { ...context.repo, issue_number: issue.number };
  const { data } = await github.rest.issues.listLabelsOnIssue({ ...target, per_page: 100 });
  const current = data.map((item) => item.name);

  if (!current.includes(label)) {
    await github.rest.issues.addLabels({ ...target, labels: [label] });
  }
  for (const name of current.filter((item) => MANAGED.has(item) && item !== label)) {
    try {
      await github.rest.issues.removeLabel({ ...target, name });
    } catch (err) {
      if (err.status !== 404) throw err; // 그사이 사람이 먼저 뗀 라벨
    }
  }
  core.info(`#${issue.number}: ${label} 라벨로 맞췄습니다.`);
};
