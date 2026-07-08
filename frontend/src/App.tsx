import { useState, useRef } from 'react';
import { streamChatCompletion, type ChatMessage } from './api/client';
import { ChatWindow } from './components/ChatWindow';
import { MessageInput } from './components/MessageInput';

function getSessionId(): string {
  const key = 'health-agent-session-id';
  let id = localStorage.getItem(key);
  if (!id) {
    id = crypto.randomUUID();
    localStorage.setItem(key, id);
  }
  return id;
}

export function App() {
  const [messages, setMessages] = useState<ChatMessage[]>([]);
  const [sending, setSending] = useState(false);
  const sessionId = useRef(getSessionId());

  const send = async (text: string) => {
    const nextMessages: ChatMessage[] = [...messages, { role: 'user', content: text }];
    setMessages([...nextMessages, { role: 'assistant', content: '' }]);
    setSending(true);
    try {
      await streamChatCompletion(nextMessages, sessionId.current, (delta) => {
        setMessages((prev) => {
          const updated = [...prev];
          updated[updated.length - 1] = {
            role: 'assistant',
            content: updated[updated.length - 1].content + delta,
          };
          return updated;
        });
      });
    } catch (err) {
      setMessages((prev) => [...prev, { role: 'assistant', content: `Error: ${(err as Error).message}` }]);
    } finally {
      setSending(false);
    }
  };

  const handleApprovalDecision = (decision: 'approve' | 'reject') => {
    send(decision === 'approve' ? 'Approved.' : 'Rejected.');
  };

  return (
    <div style={{ maxWidth: 720, margin: '0 auto', height: '100vh', display: 'flex', flexDirection: 'column' }}>
      <h1 style={{ padding: '16px 16px 0' }}>Health Agent</h1>
      <div style={{ flex: 1, overflowY: 'auto' }}>
        <ChatWindow messages={messages} onApprovalDecision={handleApprovalDecision} />
      </div>
      <MessageInput onSend={send} disabled={sending} />
    </div>
  );
}
