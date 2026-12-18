"""Local, deterministic Ollama fixture for testing the installed Swift request path."""
import json
import os
import sys
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path


class Ollama(BaseHTTPRequestHandler):
    feedback_counts = {}

    def do_GET(self):
        if self.path.startswith("/v1/models"):
            if not self.authorized():
                return
            ids = ["fixture-chat", "text-embedding-3-small"]
            if self.headers.get("x-api-key"):
                self.send_json({"data": [{"id": i, "display_name": i.title()} for i in ids],
                                "has_more": False})
            else:
                self.send_json({"object": "list", "data": [{"id": i} for i in ids]})
            return
        self.send_json({"models": [{"name": "margin-fixture"}]})

    def authorized(self):
        anthropic = self.headers.get("x-api-key")
        if anthropic:
            assert self.headers.get("anthropic-version") == "2023-06-01"
            assert self.headers.get("Authorization") is None
        key = anthropic or (self.headers.get("Authorization") or "").removeprefix("Bearer ")
        if key != "fixture-key":
            body = json.dumps({"error": {"message": "invalid api key"}}).encode()
            self.send_response(401)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return False
        return True

    def remote(self, body):
        """OpenAI-compatible and Anthropic Messages streams for the remote API path."""
        if not self.authorized():
            return
        anthropic = self.path == "/v1/messages"
        assert body["stream"] and body["model"] == "fixture-chat"
        if anthropic:
            system, messages = body["system"], body["messages"]
            assert body["max_tokens"] > 0 and "response_format" not in body
        else:
            assert body["messages"][0]["role"] == "system" and body["max_tokens"] > 0
            system, messages = body["messages"][0]["content"], body["messages"][1:]
        assert not any(k in body for k in ("reasoning_effort", "enable_thinking", "thinking")), body
        roles = [m["role"] for m in messages]
        assert roles[0] == "user" and all(a != b for a, b in zip(roles, roles[1:])), roles
        json_mode = "Return JSON in schema order" in system
        assert anthropic or (("response_format" in body) == json_mode)
        if '"const" : "word"' in system or '"const": "word"' in system:
            content = json.dumps(dict(mode="word", meaning="页边", partOfSpeech="名词",
                                      examples=[dict(english="A margin.", chinese="页边。")] * 3))
            if anthropic:
                content = "```json\n" + content + "\n```"
        elif "dictionary" in system:
            content = "页边、余地"
        else:
            content = "Remote follow-up " + messages[-1]["content"]
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        chunks = [content[i:i + 9] for i in range(0, len(content), 9)]
        if anthropic:
            events = [("message_start", {"type": "message_start"})]
            events += [("content_block_delta", {"type": "content_block_delta", "index": 0,
                        "delta": {"type": "text_delta", "text": c}}) for c in chunks]
            events += [("message_delta", {"type": "message_delta", "delta": {"stop_reason": "end_turn"}}),
                       ("message_stop", {"type": "message_stop"})]
            for name, data in events:
                self.wfile.write(f"event: {name}\ndata: {json.dumps(data)}\n\n".encode())
        else:
            for c in chunks:
                row = {"choices": [{"index": 0, "delta": {"content": c}, "finish_reason": None}]}
                self.wfile.write(f"data: {json.dumps(row)}\n\n".encode())
            row = {"choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]}
            self.wfile.write(f"data: {json.dumps(row)}\n\ndata: [DONE]\n\n".encode())
        self.wfile.flush()

    def send_json(self, obj):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps(obj).encode())

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path in ("/v1/chat/completions", "/v1/messages"):
            self.remote(body)
            return
        if self.path == "/api/pull":
            assert body["stream"]
            self.send_response(200)
            self.send_header("Content-Type", "application/x-ndjson")
            self.end_headers()
            rows = [{"status": "pulling", "digest": "a", "total": 800, "completed": 0},
                    {"status": "pulling", "digest": "a", "total": 800, "completed": 800},
                    {"status": "pulling", "digest": "b", "total": 200, "completed": 200},
                    {"status": "success"}]
            if body["model"] == "fail":
                rows = [{"error": "fixture failure"}]
            for i, row in enumerate(rows):
                if i == 1:
                    time.sleep(0.7)
                self.wfile.write(json.dumps(row).encode() + b"\n")
                self.wfile.flush()
            return
        if self.path == "/api/show":
            self.send_json({"capabilities": ["completion"]})
            return
        assert body["stream"] and body["think"] is False and body["keep_alive"] == 30
        if "format" not in body and "CET-6" in body["messages"][0]["content"]:
            assert "take part in" in body["messages"][1]["content"]
            content = "Progress\nThe children took part in the debate. They changed the rules!"
        elif "format" not in body and "Use Simplified Chinese" in body["messages"][0]["content"]:
            text = body["messages"][1]["content"]
            assert ("dictionary" in body["messages"][0]["content"]) == (text == "decision")
            content = {"decision": "决定、抉择", "make a decision": "做决定",
                       "We need to make a decision.": "我们需要做决定。"}[text]
        elif "format" not in body:
            if os.getenv("MARGIN_TEST") == "followup-scroll":
                content = "abcdefghij\n" * 65
            elif os.getenv("MARGIN_TEST") == "study-followup":
                messages = body["messages"]
                context = json.loads(messages[1]["content"])
                assert context in ({"selection": "hear me out", "explanation": "Study feedback"},
                                   {"selection": "I choose today.", "explanation": "Study feedback"})
                question = messages[-1]["content"]
                if question == "fail":
                    self.send_error(500)
                    return
                i = int(question[1:])
                history = [m["content"] for m in messages[2:-1]]
                assert history == [v for n in range(max(0, i - 3), i) for v in (f"Q{n}", f"A{n}")]
                content = f"A{i}"
            else:
                content = "Follow-up answer."
        elif "expressions" in body["format"]["properties"]:
            assert "CET-6" in body["messages"][0]["content"]
            content = json.dumps(dict(
                                      expressions=[dict(sentenceNumber=1, pattern="Take part in ...",
                                                        usage="参与", example="Take part in a race.")]))
        elif "explanation" in body["format"]["properties"]:
            result = "Study feedback"
            if os.getenv("MARGIN_TEST") == "study-feedback":
                prompt = body["messages"][0]["content"]
                kind = "phrase" if "整体含义" in prompt else "word" if "相关词形" in prompt else "example"
                count = self.feedback_counts.get(kind, 0) + 1
                self.feedback_counts[kind] = count
                result = f"{kind} {count}" if count < 3 else ""
            content = json.dumps(dict(explanation=result))
        elif body["format"]["properties"]["mode"]["const"] == "word":
            content = json.dumps(dict(mode="word", meaning="页边", partOfSpeech="名词",
                                      examples=[dict(english="A margin.", chinese="页边。")] * 3))
        else:
            content = json.dumps(dict(mode="sentence", translation="一个短句。", phrases=[],
                                      structure="名词短语", grammar="冠词", pattern="A ...",
                                      patternExample="A book.", patternTranslation="一本书。"))
        self.send_response(200)
        self.end_headers()
        for start in range(0, len(content), 11):
            self.wfile.write((json.dumps({"message": {"content": content[start:start+11]}}) + "\n").encode())
            if os.getenv("MARGIN_TEST") == "followup-scroll" and "format" not in body:
                time.sleep(0.09)
        self.wfile.write(b'{"done":true}\n')


server = HTTPServer(("127.0.0.1", 0), Ollama)
Path(sys.argv[1]).write_text(str(server.server_port))
server.serve_forever()
