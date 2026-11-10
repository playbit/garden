fn key k Key = {
  keys = keys + 1;
  print CLICKER "key " k.code (keyword k.value) " for node " k.node "\n";
};
