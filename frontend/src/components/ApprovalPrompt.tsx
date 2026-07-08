const MARKER = 'APPROVAL NEEDED:';

export function extractApproval(content: string): string | null {
  if (!content.includes(MARKER)) return null;
  return content.split(MARKER)[1]?.trim() ?? '';
}

export function ApprovalPrompt({
  draftText,
  onDecision,
}: {
  draftText: string;
  onDecision: (decision: 'approve' | 'reject') => void;
}) {
  return (
    <div style={{ border: '1px solid #d08770', borderRadius: 8, padding: 12, marginTop: 8 }}>
      <div style={{ fontWeight: 600, marginBottom: 4 }}>Approval needed before posting:</div>
      <div style={{ whiteSpace: 'pre-wrap', marginBottom: 8 }}>{draftText}</div>
      <button onClick={() => onDecision('approve')} style={{ marginRight: 8 }}>
        Approve
      </button>
      <button onClick={() => onDecision('reject')}>Reject</button>
    </div>
  );
}
