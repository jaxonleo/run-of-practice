// Who wrote a note, from the team's staff (never a stored copy of the name);
// one sent from a helper link is signed with whatever the helper typed.
export function noteAuthorName(note, team) {
  if (note.authorKind === "anonymous") return (note.authorLabel || "A helper") + " (helper)";
  const c = note.createdBy && team && (team.coaches || []).find(c => c.userId === note.createdBy);
  return (c && c.name) || "A coach";
}
