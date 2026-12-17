import json,sys
from http.server import BaseHTTPRequestHandler,HTTPServer

def chunk(delta, finish=None):
    return {"id":"x","object":"chat.completion.chunk","model":"stub",
            "choices":[{"index":0,"delta":delta,"finish_reason":finish}]}

class H(BaseHTTPRequestHandler):
    def log_message(self,*a): pass
    def do_GET(self):
        b=json.dumps({"data":[{"id":"stub"}]}).encode();self.send_response(200);self.send_header("content-type","application/json");self.end_headers();self.wfile.write(b)
    def do_POST(self):
        n=int(self.headers.get("content-length",0));req=json.loads(self.rfile.read(n))
        msgs=req["messages"];last=msgs[-1]
        sys.stderr.write("REQ roles=%s stream=%s\n"%([m["role"] for m in msgs],req.get("stream")));sys.stderr.flush()
        utext=[m for m in msgs if m["role"]=="user"][-1]["content"]
        if isinstance(utext,list): utext=" ".join(p.get("text","") for p in utext)
        effort=req.get("reasoning_effort")
        sys.stderr.write("EFFORT %s\n"%effort);sys.stderr.flush()
        tools_since=0
        for m in reversed(msgs):
            if m["role"]=="user": break
            if m["role"]=="tool": tools_since+=1
        if utext == "count?":
            n=sum(1 for m in msgs if m["role"]=="user")
            self.send_response(200);self.send_header("content-type","text/event-stream");self.end_headers()
            for e in (chunk({"role":"assistant","content":"users=%d"%n}),chunk({},"stop")): self.wfile.write(("data: "+json.dumps(e)+"\n\n").encode())
            self.wfile.write(b"data: [DONE]\n\n")
            return
        if utext == "effort?" or utext == "think":
            self.send_response(200);self.send_header("content-type","text/event-stream");self.end_headers()
            evs=[]
            if utext=="think": evs.append(chunk({"role":"assistant","reasoning_content":"considering the question"}))
            evs += [chunk({"role":"assistant","content":"effort=%s"%effort}), chunk({},"stop")]
            for e in evs: self.wfile.write(("data: "+json.dumps(e)+"\n\n").encode())
            self.wfile.write(b"data: [DONE]\n\n")
            return
        if utext == "multi" and tools_since < 3:
            self.send_response(200);self.send_header("content-type","text/event-stream");self.end_headers()
            d={"role":"assistant","tool_calls":[{"index":0,"id":"m%d"%tools_since,"type":"function","function":{"name":"read","arguments":json.dumps({"path":"out.txt"})}}]}
            for e in (chunk(d),chunk({},"tool_calls")): self.wfile.write(("data: "+json.dumps(e)+"\n\n").encode())
            self.wfile.write(b"data: [DONE]\n\n")
            return
        if utext == "fail-stream":
            self.send_response(200);self.send_header("content-type","text/event-stream");self.end_headers()
            for event in (chunk({"role":"assistant","content":"Partial fixture reply"}),
                          {"error":{"message":"Memory pressure. Retry.","type":"overloaded_error",
                                    "code":"overloaded","retry_after_secs":2}}):
                self.wfile.write(("data: "+json.dumps(event)+"\n\n").encode())
            return
        if utext == "recover-context":
            prior = [m["content"] for m in msgs[:-1] if m["role"]=="user"]
            recovered = any("bash" in str(text) for text in prior) and all("fail-stream" not in str(text) for text in prior)
            delta={"role":"assistant","content":"Context recovered" if recovered else "Context missing"};fin="stop"
        elif last["role"]=="tool":
            delta={"role":"assistant","content":"done: "+str(last["content"])[:40]};fin="stop"
        else:
            if utext.startswith("read:"): nm,ar="read",{"path":utext[5:].strip()}
            elif utext.startswith("write:"): nm,ar="write",{"path":utext[6:].strip(),"content":"x"}
            elif utext.startswith("bash:"): nm,ar="bash",{"command":utext[5:].strip()}
            elif utext.startswith("slow"): nm,ar="bash",{"command":"sleep 30; touch slow_done"}
            else: nm,ar="bash",{"command":"echo hi > out.txt && cat out.txt"}
            delta={"role":"assistant","tool_calls":[{"index":0,"id":"c1","type":"function","function":{"name":nm,"arguments":json.dumps(ar)}}]};fin="tool_calls"
        if req.get("stream"):
            self.send_response(200);self.send_header("content-type","text/event-stream");self.end_headers()
            for d,f in ((delta,None),({},fin)):
                self.wfile.write(("data: "+json.dumps(chunk(d,f))+"\n\n").encode())
            self.wfile.write(b"data: [DONE]\n\n")
        else:
            b=json.dumps({"id":"x","object":"chat.completion","model":"stub","choices":[{"index":0,"message":delta,"finish_reason":fin}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}).encode()
            self.send_response(200);self.send_header("content-type","application/json");self.end_headers();self.wfile.write(b)
HTTPServer(("127.0.0.1",18999),H).serve_forever()
