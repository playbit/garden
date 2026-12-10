#!/usr/bin/env python3
# serve.py PORT MODEL [Q4]: an OpenAI-style chat server over `q4 serve`, enough for the G graders
# (newbench.py, mlxbench.py): POST /v1/chat/completions, greedy, thinking off; GET /health.
# It renders llama.cpp's Qwen4 chat template (models/templates/Qwen4-35B-A3B.jinja) for system,
# developer, user and assistant messages of text, as llama-server does with reasoning_effort "none"
# or "off": thinking off, which is all the graders ask for. Tools, media and thinking are refused.
# serve.py --render < BODY prints the prompt a request body renders to, for checking the template.
import json, subprocess, sys, threading, time
from http.server import BaseHTTPRequestHandler, HTTPServer


class Refused(Exception):
    pass


def text_of(content):
    if content is None:
        return ''
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        out = ''
        for part in content:
            if isinstance(part, str):
                out += part
            elif isinstance(part, dict) and part.get('type') == 'text':
                out += part.get('text') or ''
            else:
                raise Refused('only text content is supported')
        return out
    return json.dumps(content)


def render(body):
    effort = body.get('reasoning_effort')
    kw = body.get('chat_template_kwargs') or {}
    if not (effort in ('none', 'off') or (effort is None and kw.get('enable_thinking') is False)):
        raise Refused('only thinking off is supported: reasoning_effort "none" or "off"')
    if body.get('tools'):
        raise Refused('tools are not supported')
    p = '<|im_start|>system\nReasoning effort is set to off.<|im_end|>\n'
    for m in body.get('messages') or []:
        role = m.get('role')
        role = 'system' if role == 'developer' else role
        if role in ('system', 'user'):
            p += '<|im_start|>' + role + '\n' + text_of(m.get('content')) + '<|im_end|>\n'
        elif role == 'assistant':
            if m.get('tool_calls'):
                raise Refused('tool calls are not supported')
            r = m.get('reasoning_content', m.get('reasoning'))
            p += '<|im_start|>assistant\n<think>' + text_of(r).strip() + '</think>' + text_of(m.get('content')).strip() + '<|im_end|>\n'
        else:
            raise Refused('unsupported role %r' % role)
    return p + '<|im_start|>assistant\n<think></think>'


class Engine:
    def __init__(self, q4, model):
        self.p = subprocess.Popen([q4, 'serve', model], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.lock = threading.Lock()
        if self.p.stdout.readline() != b'ready\n':
            raise RuntimeError('q4 serve did not start')

    def gen(self, prompt, max_tokens):
        data = prompt.encode('utf-8')
        with self.lock:
            self.p.stdin.write(b'gen %d %d\n' % (max_tokens, len(data)) + data)
            self.p.stdin.flush()
            head = self.p.stdout.readline().decode()
            if not head:
                raise RuntimeError('q4 serve ended')
            if head.startswith('err '):
                raise Refused(head[4:].strip())
            _, n_prompt, n_gen, finish, t_prompt, t_gen, nbytes = head.split()
            text = self.p.stdout.read(int(nbytes)).decode('utf-8', 'replace')
        return text, int(n_prompt), int(n_gen), finish, float(t_prompt), float(t_gen)


def handler(engine, alias):
    class H(BaseHTTPRequestHandler):
        def reply(self, code, obj):
            b = json.dumps(obj).encode()
            self.send_response(code)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(b)))
            self.end_headers()
            self.wfile.write(b)

        def do_GET(self):
            if self.path == '/health':
                self.reply(200, {'status': 'ok'})
            else:
                self.reply(404, {'error': 'not found'})

        def do_POST(self):
            if self.path != '/v1/chat/completions':
                return self.reply(404, {'error': 'not found'})
            try:
                body = json.loads(self.rfile.read(int(self.headers.get('Content-Length', 0))))
                if body.get('stream'):
                    raise Refused('streaming is not supported')
                if (body.get('temperature') or 0) > 0:
                    raise Refused('only greedy decoding (temperature 0) is supported')
                text, n_prompt, n_gen, finish, t_prompt, t_gen = engine.gen(render(body), int(body.get('max_tokens') or 1500))
            except Refused as e:
                return self.reply(400, {'error': {'message': str(e), 'type': 'invalid_request_error'}})
            sys.stderr.write('prompt %d tokens %.0f tok/s, %d generated %.1f tok/s, %s\n' %
                             (n_prompt, n_prompt / max(t_prompt, 1e-9), n_gen, max(n_gen - 1, 0) / max(t_gen, 1e-9), finish))
            self.reply(200, {
                'id': 'chatcmpl-q4', 'object': 'chat.completion', 'created': int(time.time()), 'model': alias,
                'choices': [{'index': 0, 'message': {'role': 'assistant', 'content': text}, 'finish_reason': finish}],
                'usage': {'prompt_tokens': n_prompt, 'completion_tokens': n_gen, 'total_tokens': n_prompt + n_gen},
                # as llama-server reports them, for speed.py
                'timings': {'prompt_n': n_prompt, 'prompt_ms': t_prompt * 1e3,
                            'prompt_per_second': n_prompt / max(t_prompt, 1e-9),
                            'predicted_n': n_gen, 'predicted_ms': t_gen * 1e3,
                            'predicted_per_second': max(n_gen - 1, 0) / max(t_gen, 1e-9)},
            })

        def log_message(self, fmt, *args):
            pass
    return H


if __name__ == '__main__':
    if sys.argv[1:2] == ['--render']:
        sys.stdout.write(render(json.load(sys.stdin)))
        sys.exit(0)
    port, model = int(sys.argv[1]), sys.argv[2]
    engine = Engine(sys.argv[3] if len(sys.argv) > 3 else './q4', model)
    HTTPServer(('127.0.0.1', port), handler(engine, 'qwen4-g')).serve_forever()
