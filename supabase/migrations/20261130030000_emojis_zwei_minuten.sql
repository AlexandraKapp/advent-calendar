-- „3 Emojis“ (aufgabe): 2 Minuten statt 60 Sekunden
update public.doors set countdown = 120 where kind = 'aufgabe' and countdown is not null;
