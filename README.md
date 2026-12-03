# DeetStats

A World of Warcraft: Forever addon that shows what the stats on an item actually give you.

Item tooltips are left as they are, and get a bordered **pink** box, titled *This item gives* and placed under all of the item's stat and equip lines, with the **total** of what the item gives you (pink, so it can't be confused with the game's green item text):

```
+7 Stamina
+9 Intellect (+9.4)
+8 Attack Power
┌─ This item gives ────┐
│ +70 Health           │
│ +140 Mana            │
│ +0.16% Spell Crit    │
│ +2.8 Magic Damage    │
│ +17.4 Attack Power   │
└──────────────────────┘
```

Values that also appear on the item or its enchant are added in, so `+8 Attack Power` on the item plus 9.4 attack power from Intellect shows as `+17.4 Attack Power` in the box. Enchants count towards the totals too.

**Hold Shift** to swap to the detailed view, which shows the sub-values under each individual stat instead, indented and one font size smaller. Enchant lines are shown in yellow:

```
+7 Stamina
    +70 Health
+9 Intellect (+9.4)
    +140 Mana
    +0.16% Spell Crit
    +9.4 Attack Power
    +2.8 Magic Damage
```

The `Equip:` prefix is removed from every equip line, and common stat effects are rewritten in the `+X Stat` style, e.g. `Equip: Increases damage and healing done by magical spells and effects by up to 4.` becomes `+4 Magic Damage`, `Equip: Restores 8 health per 5 sec.` becomes `+8 Health per 5 sec`, and `Equip: Improves your chance to hit by 1%.` becomes `+1% Hit`. Other equip effects (procs and so on) keep their text, just without `Equip:`.

## What it calculates

| Stat | Shows |
|---|---|
| Strength | Attack Power, Block Value (shield classes) |
| Agility | Crit, Dodge, Armor, Attack Power / Ranged Attack Power where the class gets it |
| Stamina | Health (including % health bonuses) |
| Intellect | Mana, Spell Crit (mana classes) |
| Spirit | Mana regen outside the 5-second rule, out-of-combat health regen |

## Talents and passives

DeetStats reads the tooltip text of your **learned talents** (via the `C_ClassTalents` / `C_Traits` talent system) and **passive spells**, and applies what it finds:

- **% stat bonuses**, e.g. *Ancestral Knowledge*: "Increases your Intellect by 4%"
- **Stat conversions**, e.g. *Mental Dexterity*: "Increases your Attack Power by an amount equal to 100% of your Intellect", or *Mental Quickness*: spell damage and healing from Intellect

Because it reads the in-game text, the numbers follow the actual rank you have. If a talent boosts a stat, the real amount is shown in parentheses on the stat line, e.g. `+10 Stamina (+11)`. Temporary buffs such as Blessing of Kings and conditional effects (procs, forms, "while ..." effects) are deliberately ignored.

## Commands

- `/deetstats` lists every talent and passive modifier that was detected.
- `/deetstats talents` prints the raw text of learned talents and passives that mention a percentage.

## Install

Copy the `DeetStats` folder into `World of Warcraft/_forever_/Interface/AddOns/`.

## Limitations

- English client only (talent text is parsed in English).
- Base formulas (health per Stamina, mana per Intellect, crit per Agility and so on) use classic values. Crit and dodge ratios are level 60 values unless the client provides them.

## Releasing

Pushing a version tag (e.g. `git tag v1.2.0 && git push origin v1.2.0`) runs a GitHub Action that builds the zip and uploads it to CurseForge, using the tagged commit's message as the changelog. It needs the `CF_API_KEY` repository secret.
