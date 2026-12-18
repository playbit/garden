fn main ready wchan int = {
  use desktop.root
  bedrock platform.BEDROCK
  try sendraw ready (encode (prog fs.main)) None
  root.run ready (binary platform.SOURCE) root.Start { prog home.drawings.session, root.Drawings } (model ())
}

-- A local model is a separate choice. Do not bring its weights into
-- the desktop's required programs.
fn model -> opt prog rchan llm.Grant = None
