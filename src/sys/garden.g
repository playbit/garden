fn main ready wchan int = {
  use desktop.root
  bedrock platform.BEDROCK
  try sendraw ready (encode (prog fs.main)) None
  root.run ready (binary platform.SOURCE) root.Start { prog home.session, root.Home } desktop.model.PROGRAM
}
