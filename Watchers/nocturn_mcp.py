"""Small stdio-only MCP adapter. The CLI owns all validation and effects."""
import json
import sys

VERSIONS = ('2025-11-25', '2025-06-18', '2025-03-26', '2024-11-05')


def catalogue(writes):
    string = {'type':'string'}
    spec = {'type':'object', 'description':'One request from guide or an undo request from apply.'}
    definitions = [
        ('describe','List Hylium Nocturn capabilities and setup protocol.',{}),
        ('doctor','Inspect local status and counts; no credentials or network calls.',{}),
        ('guide','Get a setup request and next steps for a source listed by describe.',{'source':string}),
        ('plan','Preview one change without writing. Review before asking for approval.',{'request':spec}),
        ('preview_pulse','Validate a heartbeat without writing. Use guide custom for fields.',{'request':spec})]
    if writes:
        definitions += [
            ('apply','Only after approval: apply the exact plan request with its digest. SDK changes use the server working directory.',{'request':spec,'digest':string}),
            ('pulse','Publish one approved local status. Never send sensitive details.',{'request':spec})]
    return {name:{'name':name,'description':text,
                  'inputSchema':{'type':'object','properties':fields,'required':list(fields),'additionalProperties':False},
                  'annotations':{'readOnlyHint':name not in ('apply','pulse'),'openWorldHint':False}}
            for name,text,fields in definitions}


def call(run, tools, params):
    name=params.get('name')
    args=params.get('arguments',{})
    if not isinstance(name,str) or name not in tools or not isinstance(args,dict):
        raise ValueError
    fields=tools[name]['inputSchema']['properties']
    if args.keys()!=fields.keys() or any(not isinstance(args[k],str if v['type']=='string' else dict) for k,v in fields.items()):
        raise ValueError
    command={'guide':['guide',args.get('source')], 'apply':['apply',args.get('digest')],
             'preview_pulse':['pulse'], 'pulse':['pulse','--confirm']}.get(name,[name])
    output=run(command,args.get('request'))
    return {'content':[{'type':'text','text':json.dumps(output)}],'isError':not output['ok']}


def serve(run, decode, writes):
    tools=catalogue(writes)
    initialized=False
    stream=sys.stdin.buffer
    while True:
        line=stream.readline(16385)
        if not line:
            return
        reply={'jsonrpc':'2.0','id':None}
        try:
            if len(line)>16384:
                while line and not line.endswith(b'\n'):
                    line=stream.readline(16385)
                raise ValueError
            req=decode(line)
            if req.get('jsonrpc')!='2.0' or not isinstance(req.get('method'),str):
                raise ValueError
            if 'id' not in req:
                continue  # notifications cannot invoke tools
            if type(req['id']) not in (str,int):
                raise ValueError
            reply['id']=req['id']
            method=req['method']
            params=req.get('params',{})
            if not isinstance(params,dict):
                raise ValueError
            if method=='initialize':
                version=params.get('protocolVersion')
                reply['result']={'protocolVersion':version if version in VERSIONS else VERSIONS[0],
                    'serverInfo':{'name':'hylium-nocturn','version':'1.0.0'},'capabilities':{'tools':{}}}
                initialized=True
            elif method=='ping':
                reply['result']={}
            elif not initialized:
                raise ValueError
            elif method=='tools/list':
                reply['result']={'tools':list(tools.values())}
            elif method=='tools/call':
                reply['result']=call(run,tools,params)
            else:
                reply['error']={'code':-32601,'message':'Method not found'}
        except Exception:
            reply['error']={'code':-32602,'message':'Invalid or disabled request'}
        print(json.dumps(reply),flush=True)
