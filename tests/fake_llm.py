"""Minimal OpenRouter-style endpoint for test.sh: answers PONG and records requests in /tmp/req.jsonl.
Asked to SEARCH, READENV, WRITEGO, WRITESH or BROWSE, the model calls the matching tool once if it is offered, then says FOUND-IT if the
result holds it. The same server plays SearXNG (/search) and a web page whose title only exists once its script ran (/page).
opencode offers MCP tools as JavaScript functions inside its `execute` tool, not as tools of their own."""
import json, http.server
CALLS={"SEARCH":("websearch",{"query":"needle"}),"READENV":("read",{"path":"/tmp/x.qa.env"}),
       "WRITEGO":("write",{"path":"/home/agent/fmt/x.go","content":"package main\nfunc main(){}\n"}),
       "WRITESH":("write",{"path":"/home/agent/fmt/x.sh","content":"if true; then\n        echo hi\nfi\n"}),
       "BROWSE":("execute",{"code":'return [await tools.playwright.browser_navigate({ url: "http://127.0.0.1:9000/page" }), await tools.playwright.browser_pdf_save({})]'})}
class H(http.server.BaseHTTPRequestHandler):
    def log_message(s,*a): pass
    def out(s,b,t):
        s.send_response(200); s.send_header("content-type",t); s.send_header("content-length",str(len(b))); s.end_headers(); s.wfile.write(b)
    def do_GET(s):
        if s.path.startswith("/search?"):
            ok="format=json" in s.path and "q=needle" in s.path
            return s.out(json.dumps({"results":[{"url":"http://x/1","title":"T","content":"FOUND-IT" if ok else "bad query","publishedDate":None}]}).encode(),"application/json")
        if s.path=="/page":
            return s.out(b'<title>t</title><script>document.title="FOUND"+"-IT"</script>',"text/html")
        s.out(json.dumps({"data":[{"id":"fake/model","name":"Fake","context_length":131072,"architecture":{"input_modalities":["text"],"output_modalities":["text"]},"supported_parameters":["tools"],"pricing":{"prompt":"0","completion":"0"}}]}).encode(),"application/json")
    def do_POST(s):
        body=s.rfile.read(int(s.headers["content-length"])); open("/tmp/req.jsonl","ab").write(body+b"\n")
        c=lambda d,f=None:"data: "+json.dumps({"id":"x","object":"chat.completion.chunk","created":1,"model":"fake/model","choices":[{"index":0,"delta":d,"finish_reason":f}]})+"\n\n"
        r=json.loads(body); said=json.dumps(r["messages"]); names=[t["function"]["name"] for t in r.get("tools",[])]
        for word,(tool,args) in CALLS.items():
            if word in said and tool in names and r["messages"][-1]["role"]!="tool":
                call={"index":0,"id":"c1","type":"function","function":{"name":tool,"arguments":json.dumps(args)}}
                return s.out((c({"role":"assistant","tool_calls":[call]})+c({},"tool_calls")+"data: [DONE]\n\n").encode(),"text/event-stream")
        s.out((c({"role":"assistant","content":"FOUND-IT" if "FOUND-IT" in said else "PONG"})+c({},"stop")+"data: [DONE]\n\n").encode(),"text/event-stream")
http.server.ThreadingHTTPServer(("127.0.0.1",9000),H).serve_forever()
