"""Optional interoperability test: run after packaging with the Python MCP SDK installed."""
import asyncio
import json
from pathlib import Path
import tempfile

APP=Path(__file__).resolve().parents[1]/'dist/Hylium Nocturn.app/Contents/MacOS/AgentDashboardBlood'


async def check(home,write):
    from mcp import ClientSession, StdioServerParameters, stdio_client
    args=['--agent','mcp']+(['--allow-writes'] if write else [])
    server=StdioServerParameters(command=str(APP),args=args,cwd=home,env={'HOME':str(home)})
    async with stdio_client(server) as (reader,writer),ClientSession(reader,writer) as client:
        init=await client.initialize()
        names=[tool.name for tool in (await client.list_tools()).tools]
        assert ('apply' in names)==write
        async def run(name,**params):
            result=await client.call_tool(name,params)
            obj=json.loads(result.content[0].text)
            assert obj['ok'],obj.get('error')
            return obj
        assert (await run('describe'))['name']=='Hylium Nocturn'
        assert (await run('doctor'))['editors']['cursor']=='absent'
        req=(await run('guide',source='cursor'))['request']
        preview=await run('plan',request=req)
        target=home/'.cursor/hooks.json'
        assert not target.exists()
        if write:
            receipt=await run('apply',request=req,digest=preview['digest'])
            assert target.exists() and (await run('doctor'))['editors']['cursor']=='installed'
            undo=receipt['rollback']
            await run('apply',request=undo,digest=(await run('plan',request=undo))['digest'])
            assert not target.exists()
        print('MCP SDK:',init.serverInfo.name if hasattr(init,'serverInfo') else 'initialized',names,'OK')


if __name__=='__main__':
    with tempfile.TemporaryDirectory() as folder:
        for flag in (False,True):
            asyncio.run(check(Path(folder).resolve(),flag))