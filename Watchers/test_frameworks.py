"""Optional real-framework smoke. Uses local work only, no model/provider access."""
import asyncio
import json
import os
from pathlib import Path
import socket
import sys
import tempfile
from typing import TypedDict


def offline(*args, **kwargs):
    raise OSError('offline smoke test')


def run():
    from hylium import watch
    from langgraph.graph import START, END, StateGraph
    from autogen_agentchat.agents import BaseChatAgent
    from autogen_agentchat.messages import TextMessage
    from autogen_agentchat.base import Response
    from autogen_core.models import RequestUsage
    from crewai import Crew, Agent, Task, BaseLLM
    from importlib.metadata import version

    class Local(BaseLLM):
        def call(self, messages, *args, **kwargs):
            return 'Final Answer: offline result'
        def supports_function_calling(self):
            return False

    class Echo(BaseChatAgent):
        @property
        def produced_message_types(self):
            return (TextMessage,)
        async def on_messages(self, messages, cancellation_token):
            return Response(chat_message=TextMessage(content='offline result', source=self.name,
                             models_usage=RequestUsage(prompt_tokens=3, completion_tokens=4)))
        async def on_reset(self, cancellation_token):
            pass

    class State(TypedDict):
        step: int

    task_agent = Agent(role='Worker', goal='Return result', backstory='Local test',
                       llm=Local(model='local'), allow_delegation=False, max_iter=2)
    task = Task(description='Local fixture', expected_output='offline result', agent=task_agent)
    crew = Crew(agents=[task_agent], tasks=[task], verbose=False)
    with watch('Research') as agent:
        assert 'offline result' in agent.kickoff(crew).raw
    g = StateGraph(State)
    g.add_node('increment',lambda state: {'step':state['step']+1})
    g.add_edge(START,'increment')
    g.add_edge('increment',END)
    graph = g.compile()
    with watch('Graph') as agent:
        assert agent.invoke(graph, {'step':1})['step']==2
        assert asyncio.run(agent.ainvoke(graph, {'step':2}))['step']==3
    with watch('Team') as agent:
        result = asyncio.run(agent.run(Echo('Echo','Test'),task='not public'))
        assert result.messages[-1].content=='offline result'
    rows = [json.loads(path.read_text()) for path in Path.home().glob('.local/state/hylium/agents/*.json')]
    assert {row['source'] for row in rows}=={'crewai','langgraph','autogen'}
    assert all(row['status']=='finished' for row in rows)
    assert next(row for row in rows if row['source']=='autogen')['tokens']==7
    assert not any(x in json.dumps(rows) for x in ['not public','offline result','Local fixture'])
    print('Real offline framework calls passed:', {k:version(k) for k in ('crewai','langgraph','autogen-agentchat')})


if __name__ == '__main__':
    sys.path.insert(0,str(Path(__file__).resolve().parent))
    socket.socket.connect = socket.socket.connect_ex = socket.create_connection = socket.getaddrinfo = offline
    with tempfile.TemporaryDirectory() as tmp:
        home = str(Path(tmp).resolve())
        os.environ.clear()
        os.environ.update(HOME=home, TMPDIR=home, PATH='/usr/bin:/bin', OTEL_SDK_DISABLED='true',
                          CREWAI_DISABLE_TELEMETRY='true', CREWAI_TRACING_ENABLED='false',
                          DO_NOT_TRACK='1', LITELLM_LOCAL_MODEL_COST_MAP='True')
        os.chdir(home)
        run()
