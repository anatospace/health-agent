import type { ChatMessage } from '../api/client';
import { ApprovalPrompt, extractApproval } from './ApprovalPrompt';

export function ChatWindow({
  messages,
  onApprovalDecision,
}: {
  messages: ChatMessage[];
  onApprovalDecision: (decision: 'approve' | 'reject') => void;
}) {
  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 12, padding: 16 }}>
      {messages.map((message, i) => {
        const approvalDraft = message.role === 'assistant' ? extractApproval(message.content) : null;
        const isLastMessage = i === messages.length - 1;
        return (
          <div key={i} style={{ alignSelf: message.role === 'user' ? 'flex-end' : 'flex-start', maxWidth: '80%' }}>
            <div style={{ fontSize: 12, opacity: 0.6 }}>{message.role}</div>
            <div style={{ whiteSpace: 'pre-wrap' }}>{message.content}</div>
            {approvalDraft !== null && isLastMessage && (
              <ApprovalPrompt draftText={approvalDraft} onDecision={onApprovalDecision} />
            )}
          </div>
        );
      })}
    </div>
  );
}
