import time,os,json,sys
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
        sys.stderr.write("REQ sys=%s roles=%s stream=%s\n"%(str(msgs[0]["content"])[:50],[m["role"] for m in msgs],req.get("stream")));sys.stderr.flush()
        utext=[m for m in msgs if m["role"]=="user"][-1]["content"]
        if isinstance(utext,list): utext=" ".join(p.get("text","") for p in utext)
        effort=req.get("reasoning_effort")
        sys.stderr.write("EFFORT %s\n"%effort);sys.stderr.flush()
        tools_since=0
        for m in reversed(msgs):
            if m["role"]=="user": break
            if m["role"]=="tool": tools_since+=1
        sysm=" ".join(str(m["content"]) for m in msgs if m["role"]=="system")
        if "conversation summarizer" in sysm:
            if req.get("stream"):
                self.send_response(200);self.send_header("content-type","text/event-stream");self.end_headers()
                for e in (chunk({"role":"assistant","content":"SUMMARY of earlier work"}),chunk({},"stop")): self.wfile.write(("data: "+json.dumps(e)+"\n\n").encode())
                self.wfile.write(b"data: [DONE]\n\n")
            else:
                b=json.dumps({"id":"x","object":"chat.completion","model":"stub","choices":[{"index":0,"message":{"role":"assistant","content":"SUMMARY of earlier work"},"finish_reason":"stop"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}).encode()
                self.send_response(200);self.send_header("content-type","application/json");self.end_headers();self.wfile.write(b)
            return
        if utext == "lang?":
            self.send_response(200);self.send_header("content-type","text/event-stream");self.end_headers()
            ok="English by default" in sysm and "another language, respond in that language" in sysm
            for e in (chunk({"role":"assistant","content":"english_default=%s"%ok}),chunk({},"stop")): self.wfile.write(("data: "+json.dumps(e)+"\n\n").encode())
            self.wfile.write(b"data: [DONE]\n\n")
            return
        if utext.startswith("count?"):
            n=sum(1 for m in msgs if m["role"]=="user")
            self.send_response(200);self.send_header("content-type","text/event-stream");self.end_headers()
            ptok=max(1,len(json.dumps(msgs))//4)
            # STUB_SLOW_US_PER_TOKEN simulates a cold prefill (first token after ptok*x us) for large
            # prompts. WARM: whole prefix reused (cached, fast). HOT: prefix reused but the first
            # token is slow anyway (machine load). Cached counts are reported like microMLX does.
            cached=ptok if "WARM" in utext else (max(0,ptok-1000) if "HOT" in utext else 0)
            # LOADED: the machine is busy (other apps), so the same prefill runs 2x slower.
            if ptok>=2048 and "WARM" not in utext:
                base_s = ptok * int(os.environ.get("STUB_SLOW_US_PER_TOKEN","0")) / 1e6
                time.sleep(20 if "HOT" in utext else base_s * (2 if "LOADED" in utext else 1))
            e2=chunk({},"stop"); e2["usage"]={"prompt_tokens":ptok,"completion_tokens":1,"total_tokens":ptok+1,"prompt_tokens_details":{"cached_tokens":cached}}
            for e in (chunk({"role":"assistant","content":"users=%d"%n}),e2): self.wfile.write(("data: "+json.dumps(e)+"\n\n").encode())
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
            assistants = [str(m.get("content", "")) for m in msgs[:-1] if m["role"]=="assistant"]
            recovered = (
                any("bash" in str(text) for text in prior)
                and any("fail-stream" in str(text) for text in prior)
                and any("Partial fixture reply" in a and "failed with an error" in a for a in assistants)
            )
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
            ptok=max(1,len(json.dumps(msgs))//4)   # fixture figure: about 4 characters per token
            for d,f in ((delta,None),({},fin)):
                c=chunk(d,f)
                if f: c["usage"]={"prompt_tokens":ptok,"completion_tokens":1,"total_tokens":ptok+1}
                self.wfile.write(("data: "+json.dumps(c)+"\n\n").encode())
            self.wfile.write(b"data: [DONE]\n\n")
        else:
            b=json.dumps({"id":"x","object":"chat.completion","model":"stub","choices":[{"index":0,"message":delta,"finish_reason":fin}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}).encode()
            self.send_response(200);self.send_header("content-type","application/json");self.end_headers();self.wfile.write(b)
HTTPServer(("127.0.0.1",18999),H).serve_forever()
