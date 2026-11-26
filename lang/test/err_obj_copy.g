-- expect: E019 direct:1 Place an owned object field cannot be copied, use moveobj
-- expect: E019 enclosing:1 Place an owned object field cannot be copied, use moveobj

type Child = rec n int
type Document = rec left obj Child, right obj Child
persist doc Document
fn direct = { let duplicate = doc.left }
fn enclosing = { let duplicate = doc }
