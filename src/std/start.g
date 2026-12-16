-- Explicit grants from init. Each opener takes its own pair.
type Grants = rec
  sceneout opt wchan scene.Msg,
  scenein opt rchan scene.Msg,
  clipout opt wchan arr byte,
  clipin opt rchan arr byte,
  vaultout opt wchan arr byte,
  vaultin opt rchan arr byte
