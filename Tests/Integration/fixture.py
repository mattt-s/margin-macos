"""Local, deterministic Ollama fixture for testing the installed Swift request path."""
import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path


class Ollama(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_json({"models": [{"name": "margin-fixture"}]})

    def send_json(self, obj):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps(obj).encode())

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path == "/api/show":
            self.send_json({"capabilities": ["completion"]})
            return
        assert body["stream"] and body["think"] is False and body["keep_alive"] == 30
        if "format" not in body:
            content = "Follow-up answer."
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
        self.wfile.write(b'{"done":true}\n')


server = HTTPServer(("127.0.0.1", 0), Ollama)
Path(sys.argv[1]).write_text(str(server.server_port))
server.serve_forever()
