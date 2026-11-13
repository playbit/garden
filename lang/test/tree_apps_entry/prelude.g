-- An App whose entry in the app index is more than a value of the store
-- holds: the tree's check refuses each constant of it, as an advance of a
-- ref to the tree would be refused.

type App = rec name bound 64 byte, about bound 2000000 byte, main prog arr byte;
