// Talks to OpenClaw's OpenAI-compatible endpoint, confirmed against docs.openclaw.ai:
// POST /v1/chat/completions, Authorization: Bearer <gateway token>, stream:true returns
// text/event-stream chunks in the standard OpenAI delta format, terminated by "data: [DONE]".
// The `user` field derives a stable server-side session key so the agent's memory/skills
// carry over between turns without us needing to know OpenClaw's internal session format.

export interface ChatMessage {
  role: 'user' | 'assistant';
  content: string;
}

export async function streamChatCompletion(
  messages: ChatMessage[],
  sessionId: string,
  onDelta: (content: string) => void
): Promise<void> {
  const gatewayUrl = import.meta.env.VITE_GATEWAY_URL;
  const gatewayToken = import.meta.env.VITE_GATEWAY_TOKEN;

  const res = await fetch(`${gatewayUrl}/v1/chat/completions`, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      Authorization: `Bearer ${gatewayToken}`,
    },
    body: JSON.stringify({
      model: 'openclaw/default',
      messages,
      stream: true,
      user: sessionId,
    }),
  });

  if (!res.ok || !res.body) {
    throw new Error(`Gateway request failed: ${res.status} ${res.statusText}`);
  }

  const reader = res.body.getReader();
  const decoder = new TextDecoder();
  let buffer = '';

  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    buffer += decoder.decode(value, { stream: true });

    const lines = buffer.split('\n');
    buffer = lines.pop() ?? '';

    for (const line of lines) {
      if (!line.startsWith('data: ')) continue;
      const data = line.slice('data: '.length).trim();
      if (data === '[DONE]') return;
      const parsed = JSON.parse(data);
      const delta = parsed.choices?.[0]?.delta?.content;
      if (delta) onDelta(delta);
    }
  }
}
