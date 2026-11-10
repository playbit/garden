fn serve = { for r in q.rx { try send r.reply (document r.id); }; };
