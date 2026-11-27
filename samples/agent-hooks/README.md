# 다른 에이전트 훅 형식 fixture

2026-11-23에 공식 문서에서 확인한 설정 형식과 stdin 필드입니다. `--check-agent-hooks`와 `--check-agent-events`가 이 폴더를 읽습니다. 값은 모두 가짜입니다.

| 도구 | 문서 | 설정 파일 | 형식 | 세션 id | 작업 폴더 |
|---|---|---|---|---|---|
| Codex | https://learn.chatgpt.com/docs/hooks | ~/.codex/hooks.json | `hooks.<Event>[] = {matcher?, hooks:[{type,command}]}`, timeout 초 | session_id(서브에이전트 훅도 부모 id) | cwd |
| Gemini CLI | https://geminicli.com/docs/hooks/reference/ | ~/.gemini/settings.json의 hooks | Codex와 같은 3단, timeout 밀리초 | session_id | cwd |
| Cursor | https://cursor.com/docs/agent/hooks | ~/.cursor/hooks.json | `{"version":1,"hooks":{"<event>":[{command}]}}` 2단 | conversation_id(sessionStart·sessionEnd는 session_id도) | cwd(도구 훅) 또는 workspace_roots[0] |

## 연결하는 이벤트

| 내부 ev | Codex | Gemini CLI | Cursor |
|---|---|---|---|
| session_start | SessionStart | SessionStart | sessionStart |
| busy | UserPromptSubmit, PostToolUse | BeforeAgent, AfterTool | beforeSubmitPrompt, postToolUse |
| waiting | PermissionRequest | Notification(ToolPermission) | 없음 |
| subagent_invoke·subagent_stop | SubagentStart·SubagentStop | 없음 | 없음 |
| stop | Stop, Interrupt | AfterAgent | stop |
| session_end | SessionEnd | SessionEnd | sessionEnd |

## 설계와 달라진 점

- Cursor subagentStart는 문서상 permission hook이라 빈 출력이 잘못된 JSON으로 보여 서브에이전트를 막을 수 있습니다. 걸지 않고, subagentStop만으로는 개수를 셀 수 없어 둘 다 걸지 않습니다.
- Codex PermissionRequest는 "아무 훅도 결정하지 않으면 원래 승인 흐름"이라고 문서에 있어 겁니다.
- Codex Stop·SubagentStop은 출력이 있으면 JSON이어야 하고, 출력이 없고 종료 0이면 성공입니다. SessionPet은 stdout에 쓰지 않습니다.
- Gemini CLI는 종료 0이면 stdout을 JSON으로 읽습니다. 빈 출력이라 결정이 없습니다. 활성화 키는 문서에 없습니다.
- Codex는 새 훅을 `/hooks`에서 신뢰해야 실행합니다.

## 기록하지 않는 필드

prompt, prompt_response, last_assistant_message, tool_input, tool_response, tool_output, text, user_email, message, details, task, summary.
