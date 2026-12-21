<!--
PR 제목은 squash merge 시 그대로 main의 커밋 메시지가 됩니다.
형식: <type>: <요약>
  예) feat: 챗봇 질의 API 추가
      fix: CORS 허용 도메인 누락 수정
type: feat | fix | refactor | docs | chore | ci | test
-->

## 🔗 관련 이슈
<!-- 머지되면 이슈가 자동으로 닫힙니다. 다른 레포 이슈는 Closes owner/repo#번호 -->
Closes #

## 📝 작업 내용
<!-- 무엇을, 왜 바꿨는지 -->
-

## 🔍 변경 유형
- [ ] ✨ 새 기능 (feat)
- [ ] 🐛 버그 수정 (fix)
- [ ] ♻️ 리팩토링 (refactor)
- [ ] 📝 문서 (docs)
- [ ] 🔧 설정 · 빌드 · 의존성 (chore)
- [ ] 🚀 CI/CD (ci)
- [ ] 🧪 테스트 (test)
- [ ] 💥 Breaking change (API 스펙, 환경변수, 인프라 리소스 교체 등)

## 🧪 테스트 / 검증 방법
<!-- 리뷰어가 그대로 따라 해볼 수 있게 적어 주세요 -->
-

## 📸 스크린샷 (선택)
<!-- UI가 바뀌었다면 Before / After -->
| Before | After |
| :----: | :---: |
|        |       |

## ✅ 체크리스트
- [ ] PR 제목이 컨벤션(`type: 요약`)을 따릅니다
- [ ] 셀프 리뷰를 마쳤습니다
- [ ] 로컬에서 lint / test / build를 통과했습니다
- [ ] 코드, 로그, 스크린샷에 API Key·비밀번호 등 시크릿이 없습니다
- [ ] 필요한 문서(README, `.env.example` 등)를 업데이트했습니다

<!-- 해당하는 레포의 항목만 남기고 나머지는 지워 주세요 -->
- [ ] **[backend]** API 스펙이 바뀌었다면 프론트 담당자에게 공유했습니다
- [ ] **[frontend]** 데스크톱과 모바일 화면에서 확인했습니다
- [ ] **[infra]** CI의 `terraform plan` 결과에 의도하지 않은 삭제나 교체(destroy/replace)가 없습니다

## 💬 리뷰어에게
<!-- 특히 봐줬으면 하는 부분, 고민했던 점 -->
