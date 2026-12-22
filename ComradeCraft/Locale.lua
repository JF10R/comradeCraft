-- Locale: English is the key and the default. frFR is below; other languages are in
-- Locales\*.lua (loaded first, each only for its client). tools/check_lua.py checks all of them.
local _, ns = ...

local L = setmetatable({}, { __index = function(_, k) return k end })
ns.L = L

local translations = ns.Translations or {}
translations.frFR = {
    -- Core
    ["commands: /comrade (window) | share [off] | list [off] | directory [text] | add NAME | remove NAME | peers | sync | guildping [off] | autoprice [on|off] | shop [profession] | tracker [reset] | mail NAME | scan | needs | stats | api | audit | log clear"] =
      "commandes : /comrade (fenêtre) | share [off] | list [off] | directory [texte] | add NOM | remove NOM | peers | sync | guildping [off] | autoprice [on|off] | shop [profession] | tracker [reset] | mail NOM | scan | needs | stats | api | audit | log clear",
    ["log cleared"] = "log vidé",
    ["%d lines in the log (written to disk on /reload or logout)"] =
      "%d lignes dans le log (écrit sur disque au /reload ou à la déconnexion)",
    -- Scan
    ["scan ok: %d distinct items in bags"] = "scan ok : %d objets distincts dans les sacs",
    ["DevTools_Dump missing; see WTF\\...\\SavedVariables\\ComradeCraft.lua after /reload"] =
      "DevTools_Dump absent; voir WTF\\...\\SavedVariables\\ComradeCraft.lua après /reload",
    ["audit: C_TradeSkillUI.GetAllRecipeIDs missing on this client"] =
      "audit : C_TradeSkillUI.GetAllRecipeIDs absent sur ce client",
    ["audit: open a profession window first"] = "audit : ouvre une fenêtre de profession d'abord",
    ["  %s (%d): game=%s table=%s [%d/%d]"] = "  %s (%d) : jeu=%s table=%s [%d/%d]",
    ["audit rank %d: %d ok, %d mismatches, %d missing from the table"] =
      "audit rang %d : %d ok, %d écarts, %d absentes de la table",
    ["LibProfessionDB: %d ok, %d mismatches"] = "LibProfessionDB : %d ok, %d écarts",
    ["maxTrivialLevel == grey: %d yes, %d no"] = "maxTrivialLevel == gris : %d oui, %d non",
    ["yes"] = "oui",
    ["no"] = "non",
    -- SkillLog
    ["%d crafts recorded (calibration from %d per color)"] =
      "%d crafts enregistrés (calibrage à partir de %d par couleur)",
    ["orange"] = "orange",
    ["yellow"] = "jaune",
    ["green"] = "vert",
    ["grey"] = "gris",
    [" -> factor %.2f applied"] = " -> facteur %.2f appliqué",
    ["  game color known on %d crafts: our table %d right, LibProfessionDB %d right"] =
      "  couleur du jeu connue sur %d crafts : notre table %d bonnes, LibProfessionDB %d bonnes",
    -- Tooltip / needs text
    ["needs %d"] = "besoin de %d",
    ["Group total"] = "Total du groupe",
    ["Spare in the group"] = "En surplus dans le groupe",
    ["You can give"] = "Tu peux donner",
    ["Spare items in your bags that others need. With a mailbox open, click one to prepare the mail."] =
      "Objets en surplus dans tes sacs dont d'autres ont besoin. Boîte aux lettres ouverte : clique pour préparer le courrier.",
    ["Mail full (%d attachments): send it, then click again for the rest."] =
      "Courrier plein (%d pièces jointes) : envoie-le, puis reclique pour le reste.",
    ["Open a mailbox first."] = "Ouvre d'abord une boîte aux lettres.",
    ["Nothing to give to %s."] = "Rien à donner à %s.",
    ["Attach what they need"] = "Joindre ses besoins",
    ["Type the name of a group member."] = "Tape le nom d'un membre du groupe.",
    ["You need"] = "Il te faut",
    ["Disenchant or keep?"] = "Désenchanter ou garder ?",
    ["Green and better items in your bags. Yields are estimates until your disenchants are logged."] =
      "Objets verts et mieux dans tes sacs. Rendements estimés tant que tes désenchantements ne sont pas mesurés.",
    ["Keep: enchanting target (%s)"] = "Garder : cible d'enchantement (%s)",
    ["Keep: gear for %s"] = "Garder : équipement pour %s",
    ["Sell: AH %s vs disenchant %s"] = "Vendre : HV %s contre désenchantement %s",
    ["Disenchant: %s"] = "Désenchanter : %s",
    ["the group needs these"] = "le groupe en a besoin",
    ["give to %s"] = "donner à %s",
    ["group: %d"] = "groupe : %d",
    ["now"] = "maintenant",
    ["soon"] = "bientôt",
    ["later"] = "plus tard",
    ["trainer"] = "formateur",
    ["vendor"] = "vendeur",
    ["quest"] = "quête",
    ["drop"] = "drop",
    ["container"] = "coffre",
    ["Gathering profession: levels by gathering, not crafting."] =
      "Profession de récolte : monte en récoltant, pas en craftant.",
    ["Open this profession's window once so your recipes can be read."] =
      "Ouvre la fenêtre de cette profession une fois pour lire tes recettes.",
    ["No data."] = "Aucune donnée.",
    ["Learn %s at the trainer (skill %s, %s)"] = "Aller apprendre %s au formateur (skill %s, %s)",
    ["cost unknown until you visit the trainer"] = "coût inconnu tant que tu n'as pas ouvert le formateur",
    ["Craft %d %s (%s)"] = "Crafte %d %s (%s)",
    ["Craft %dx %s (%s)"] = "Crafte %dx %s (%s)",
    ["%d %s (vendor)"] = "%d %s (vendeur)",
    [" + %d from stock"] = " + %d déjà en stock",
    ["%d %s from stock"] = "%d %s déjà en stock",
    ["With only your current recipes, you would be stuck at %d."] =
      "Avec seulement tes recettes actuelles, tu bloquerais à %d.",
    ["Uses what you already have: %s."] = "Utilise ce que tu as déjà : %s.",
    ["Buy from a vendor: %s."] = "À acheter chez un vendeur : %s.",
    ["Stuck at %d: all your known recipes are grey (no more points)."] =
      "Bloqué à %d : toutes tes recettes connues sont grises (plus aucun point).",
    ["Stuck at %d: your known recipes barely give points anymore (%d%% chance per craft at best, %d%% needed)."] =
      "Bloqué à %d : tes recettes connues ne donnent presque plus de points (%d%% de chance par craft au mieux, il en faut %d%%).",
    [" To learn: %s."] = " À apprendre : %s.",
    [" No recipe to learn found within the next 25 points."] =
      " Aucune recette à apprendre trouvée dans les 25 prochains points.",
    ["  missing %s x%d"] = "  manque %s x%d",
    -- UI
    ["just now"] = "à l'instant",
    ["%d min ago"] = "il y a %d min",
    ["%d h ago"] = "il y a %d h",
    ["What to craft:"] = "Quoi crafter :",
    ["Owned: %d / %d"] = "Possédé : %d / %d",
    ["%d profession"] = "%d profession",
    ["%d professions"] = "%d professions",
    ["%d member"] = "%d membre",
    ["%d members"] = "%d membres",
    ["Group"] = "Groupe",
    ["Plan"] = "Plan",
    ["Can craft"] = "Peut crafter",
    ["Lvl %d"] = "Niv. %d",
    ["updated %s"] = "mis à jour %s",
    ["Skill levels and the materials the group still needs. Type to find who can craft something."] =
      "Niveaux de profession et matériaux qui manquent au groupe. Tape un nom pour trouver qui peut le crafter.",
    ["Skill levels"] = "Niveaux de profession",
    ["Most wanted materials"] = "Matériaux les plus demandés",
    ["Nothing missing yet."] = "Rien ne manque pour l'instant.",
    ["Who can craft \"%s\""] = "Qui peut crafter « %s »",
    ["No recipe matches."] = "Aucune recette ne correspond.",
    ["No profession data. Open your profession windows."] =
      "Pas de données de profession. Ouvre tes fenêtres de profession.",
    ["%d recipe"] = "%d recette",
    ["%d recipes"] = "%d recettes",
    ["gear for %s"] = "équipement pour %s",
    ["upgrade for %s (+%d)"] = "upgrade pour %s (+%d)",
    ["Enchant"] = "Enchantement",
    ["Consumable"] = "Consommable",
    ["Bag"] = "Sac",
    ["Weapon"] = "Arme",
    ["Armor"] = "Armure",
    ["Reagent"] = "Composant",
    ["Other"] = "Autre",
    ["via %s"] = "via %s",
    ["Manage group"] = "Gérer le groupe",
    ["Choose what you share, and with whom."] = "Choisis ce que tu partages, et avec qui.",
    ["%d player"] = "%d joueur",
    ["%d players"] = "%d joueurs",
    ["%d request"] = "%d demande",
    ["%d requests"] = "%d demandes",
    ["Your characters"] = "Tes persos",
    ["Only checked characters are shared, and only with the players in your group."] =
      "Seuls les persos cochés sont partagés, et seulement avec les joueurs de ton groupe.",
    ["Players in your group"] = "Joueurs de ton groupe",
    ["They receive your shared characters and you see theirs."] =
      "Ils reçoivent tes persos partagés et tu vois les leurs.",
    ["Nobody yet."] = "Personne pour l'instant.",
    ["seen %s"] = "vu %s",
    ["Remove"] = "Retirer",
    ["Requests and suggestions"] = "Demandes et suggestions",
    ["Players with ComradeCraft in your guild, or who added you. Add them to share both ways."] =
      "Joueurs de ta guilde qui ont ComradeCraft, ou qui t'ont ajouté. Ajoute-les pour partager dans les deux sens.",
    ["Add"] = "Ajouter",
    ["Add a player by name"] = "Ajouter un joueur par son nom",
    ["For friends outside your guild. They must add you back."] =
      "Pour les amis hors guilde. Ils doivent t'ajouter aussi.",
    ["Options"] = "Options",
    ["Send a presence signal to the guild at login (no character data)."] =
      "Envoyer un signal de présence à la guilde à la connexion (aucune donnée de perso).",
    ["All"] = "Toutes",
    ["Hide gathering"] = "Cacher la récolte",
    ["No profession matches the filter."] = "Aucune profession ne correspond au filtre.",
    ["%d character"] = "%d perso",
    ["%d characters"] = "%d persos",
    ["Remove from group"] = "Retirer du groupe",
    -- Sync
    ["sync: sent to the players in your group"] = "sync : envoyé aux joueurs de ton groupe",
    ["%s is shared with your group"] = "%s est partagé avec ton groupe",
    ["%s is no longer shared"] = "%s n'est plus partagé",
    ["guild presence signal: on"] = "signal de présence à la guilde : activé",
    ["guild presence signal: off"] = "signal de présence à la guilde : désactivé",
    ["Share this character with the group"] = "Partager ce perso avec le groupe",
    ["not shared"] = "non partagé",
    ["  %s: %d characters, %s"] = "  %s : %d persos, %s",
    ["in the group"] = "dans le groupe",
    ["wants to join"] = "veut se joindre",
    ["suggested"] = "suggéré",
    ["no peer seen yet (they need ComradeCraft)"] = "aucun joueur vu pour l'instant (il faut ComradeCraft)",
    ["%s added to the group"] = "%s ajouté au groupe",
    ["%s contacted; added as soon as they answer"] = "%s contacté; ajouté dès qu'il répond",
    ["%s removed from the group"] = "%s retiré du groupe",
    -- Shopping, Tracker
    ["Could not create the Auctionator list (see /comrade log)."] =
      "Impossible de créer la liste Auctionator (voir /comrade log).",
    ["Nothing to buy for %s."] =
      "Rien à acheter pour %s.",
    ["Auctionator list \"ComradeCraft: %s\" created: %d items. Open the Shopping tab at the auction house."] =
      "Liste Auctionator \"ComradeCraft: %s\" créée : %d objets. Ouvre l'onglet Shopping à l'hôtel des ventes.",
    ["%d not cached yet; try again in a moment."] =
      "%d pas encore en cache; réessaie dans un instant.",
    ["Nothing to buy."] =
      "Rien à acheter.",
    ["Step panel hidden. /comrade tracker shows it again."] =
      "Panneau d'étape masqué. /comrade tracker le réaffiche.",
    ["TSM shopping (Ctrl+C to copy)"] = "Achats TSM (Ctrl+C pour copier)",
    ["Search: paste in the search box of TSM's Shopping tab."] =
      "Recherche : colle dans la barre de recherche de l'onglet Shopping de TSM.",
    ["Group: TSM, Groups, Import. Quantities are in the search above (recomputed on each click)."] =
      "Groupe : TSM, Groups, Import. Les quantités sont dans la recherche ci-dessus (recalculée à chaque clic).",
    ["TSM group \"%s\": everything bought, delete it in TSM (Groups, right-click)."] =
      "Groupe TSM \"%s\" : tout est acheté, supprime-le dans TSM (Groups, clic droit).",
    ["TSM group \"%s\": replaced by a newer one, delete it in TSM (Groups, right-click)."] =
      "Groupe TSM \"%s\" : remplacé par un plus récent, supprime-le dans TSM (Groups, clic droit).",
    ["Send now"] = "Envoyer maintenant",
    ["Show the step panel next to the profession window."] =
      "Afficher le panneau d'étape à côté de la fenêtre de profession.",
    ["Re-dock"] = "Recoller",
    ["Measured skill-up chances"] = "Chances de skill-up mesurées",
    ["The window"] =
      "La fenêtre",
    ["Left: the group, then each character. Plan = how to level a profession; Can craft = what that character can make for the group. The chips filter by profession."] =
      "À gauche : le groupe, puis chaque perso. Plan = comment monter une profession; Peut crafter = ce que ce perso peut faire pour le groupe. Les puces filtrent par profession.",
    ["Plans"] =
      "Plans",
    ["Tooltips"] =
      "Infobulles",
    ["On any material: who in the group needs it, how many, and how soon (now, soon, later). Spare stock in the group is shown too."] =
      "Sur chaque matériau : qui en a besoin dans le groupe, combien, et quand (maintenant, bientôt, plus tard). Le surplus du groupe est affiché aussi.",
    ["Step panel"] =
      "Panneau d'étape",
    ["Next to your profession window: the current step, the chance per craft, how many crafts your bags allow, and what comes next."] =
      "À côté de ta fenêtre de profession : l'étape en cours, la chance par craft, combien de crafts tes sacs permettent, et la suite.",
    ["Giving and mail"] =
      "Donner et courrier",
    ["You can give lists what you hold that others need. At a mailbox, the button beside the send frame attaches it. Nothing is ever sent for you."] =
      "Tu peux donner liste ce que tu as et dont d'autres ont besoin. À la boîte aux lettres, le bouton à côté de l'envoi l'attache. Rien n'est jamais envoyé à ta place.",
    ["Disenchant or keep"] =
      "Désenchanter ou garder",
    ["Your green items: keep one per slot your enchanting plan needs, keep upgrades for group members, sell what is worth more than its mats, disenchant the rest."] =
      "Tes objets verts : garder un par emplacement utile à ton plan d'enchantement, garder les upgrades pour le groupe, vendre ce qui vaut plus que ses mats, désenchanter le reste.",
    ["Shopping"] =
      "Achats",
    ["The Shopping list button makes an Auctionator list, or a TSM search and group to paste. TSM groups that are done are pointed out."] =
      "Le bouton Liste d'achat crée une liste Auctionator, ou une recherche et un groupe TSM à coller. Les groupes TSM terminés sont signalés.",
    ["Sharing"] =
      "Partage",
    ["Nothing is shared until you check a character in Manage group, and only with players you added who added you back."] =
      "Rien n'est partagé tant que tu ne coches pas un perso dans Gérer le groupe, et seulement avec les joueurs que tu as ajoutés et qui t'ont ajouté.",
    ["Better with"] =
      "Encore mieux avec",
    ["Replay the tour"] =
      "Revoir la visite",
    ["Welcome to ComradeCraft"] =
      "Bienvenue dans ComradeCraft",
    ["It answers one question: what should I do with what I have, for the group? 30 seconds to see the main parts."] =
      "Il répond à une question : que faire avec ce que j'ai, pour le groupe? 30 secondes pour voir l'essentiel.",
    ["Your group"] =
      "Ton groupe",
    ["Plan and Can craft"] =
      "Plan et Peut crafter",
    ["Pick a character: Plan shows how to level each profession step by step; Can craft shows what it can make for others."] =
      "Choisis un perso : Plan montre comment monter chaque profession étape par étape; Peut crafter montre ce qu'il peut faire pour les autres.",
    ["While you play"] =
      "Pendant que tu joues",
    ["Sharing is off until you check a box"] = "Le partage est désactivé tant que tu ne coches rien",
    ["Do not show again"] =
      "Ne plus afficher",
    ["Skip"] =
      "Passer",
    ["Done"] =
      "Terminé",
    ["Next"] =
      "Suivant",
    ["Help"] =
      "Aide",
    ["How ComradeCraft works, in short."] =
      "Comment fonctionne ComradeCraft, en bref.",
    ["Cheapest"] =
      "Moins chère",
    ["Profitable"] =
      "Rentable",
    ["Route:"] =
      "Route :",
    ["Picks recipes whose products sell back well. More crafts, so more mats: tooltips, the give list, mail and shopping all follow this route."] =
      "Choisit les recettes dont les produits se revendent bien. Plus de crafts, donc plus de mats : infobulles, Tu peux donner, courrier et achats suivent cette route.",
    ["Chosen by its owner."] = "Choisi par son propriétaire.",
    ["Spends the least gold, once your crafts are sold to a merchant."] =
      "Dépense le moins d'or, une fois tes objets vendus à un marchand.",
    ["Where to get it: unknown."] =
      "Où l'obtenir : inconnu.",
    ["Where to get it:"] =
      "Où l'obtenir :",
    ["and %d more"] =
      "et %d autres",
    ["Install Questie for locations; TomTom for waypoints."] =
      "Installe Questie pour les positions, TomTom pour les points de passage.",
    ["Click: waypoint to the nearest one."] =
      "Clic : point de passage vers le plus proche.",
    ["No known location for %s."] =
      "Aucune position connue pour %s.",
    ["%s: %s. Install TomTom for a waypoint."] =
      "%s : %s. Installe TomTom pour un point de passage.",
    ["Waypoint: %s"] =
      "Point de passage : %s",
    ["Mats per craft:"] = "Mats par craft :",
    ["+%d more"] = "+%d autres",
    ["Recipe and mats"] = "Recette et mats",
    ["For the group"] = "Pour le groupe",
    ["Type"] = "Type",
    ["Mats cost"] = "Coût des mats",
    ["At the trainer - skill %s - %s"] =
      "Chez le maître - compétence %s - %s",
    ["already in your bags"] =
      "déjà dans tes sacs",
    ["Cost by milestone (%s prices)"] =
      "Coût par palier (prix %s)",
    ["Cost by milestone (merchant prices; TSM or Auctionator give AH prices)"] =
      "Coût par palier (prix marchand; TSM ou Auctionator donnent les prix de l'HV)",
    ["Skill %d to %d"] =
      "Compétence %d à %d",
    ["Learn %s"] =
      "Apprendre %s",
    ["Skill"] =
      "Palier",
    ["Route"] =
      "Route",
    ["Mats"] =
      "Mats",
    ["Sold back"] =
      "Revendu",
    ["Net cost"] =
      "Coût net",
    ["nothing"] =
      "rien",
    ["unknown"] =
      "inconnu",
    ["Sold to a merchant"] =
      "Vendu au marchand",
    ["Disenchanted"] =
      "Désenchanté",
    ["At the auction house (-5%, deposit risk)"] =
      "À l'hôtel des ventes (-5 %, risque de dépôt)",
    ["Best way per item"] =
      "Meilleure option par objet",
    ["Net cost = mats minus the best resale of each item. A green + is a profit. Hover a line for the details."] =
      "Coût net = mats moins la meilleure revente de chaque objet. Un + vert est un profit. Survole une ligne pour le détail.",
    ["Next: %s"] = "Ensuite : %s",
    ["Click to expand."] = "Clique pour déplier.",
    ["Could not start the craft (see /comrade log)."] =
      "Impossible de lancer le craft (voir /comrade log).",
    ["Queue:"] =
      "File :",
    ["up to skill %d (click: this step only)"] =
      "jusqu'à la compétence %d (clic : cette étape seulement)",
    ["this step (click: up to the milestone)"] =
      "cette étape (clic : jusqu'au palier)",
    ["by hand (needs a target)"] =
      "à la main (il faut une cible)",
    ["ready"] =
      "prêt",
    ["%d ready"] =
      "%d prêts",
    ["Craft next: %dx %s"] =
      "Crafter le suivant : %dx %s",
    ["Learn %s first"] =
      "Apprends d'abord %s",
    ["Missing mats for the queue"] =
      "Il manque des mats pour la file",
    ["Nothing to craft"] =
      "Rien à crafter",
    ["%s asks %s to craft %dx %s."] =
      "%s demande à %s de crafter %dx %s.",
    ["Request %dx %s: %s."] =
      "Demande %dx %s : %s.",
    ["Request sent to %s. It is delivered as soon as you are both online."] =
      "Demande envoyée à %s. Elle arrive dès que vous êtes tous les deux en ligne.",
    ["Quantity"] =
      "Quantité",
    ["Note (optional)"] =
      "Note (facultatif)",
    ["Send request"] =
      "Envoyer la demande",
    ["Ask %s to craft %s"] =
      "Demander à %s de crafter %s",
    ["Craft requests"] =
      "Demandes de craft",
    ["%d to answer"] =
      "%d à répondre",
    ["none open"] =
      "aucune en cours",
    ["Ask a group member to craft something, or answer what they asked you."] =
      "Demande un craft à un membre du groupe, ou réponds à ce qu'on t'a demandé.",
    ["Click: ask %s to craft it."] =
      "Clic : demander à %s de le crafter.",
    ["%s for %s"] =
      "%s pour %s",
    ["asked to %s"] =
      "demandé à %s",
    ["waiting to reach the other player"] =
      "en attente de l'autre joueur",
    ["Mats: %s"] =
      "Mats : %s",
    ["your bags allow %d"] =
      "tes sacs en permettent %d",
    ["Accept"] =
      "Accepter",
    ["Decline"] =
      "Refuser",
    ["Cancel request"] =
      "Annuler",
    ["For your characters"] =
      "Pour tes persos",
    ["Your requests"] =
      "Tes demandes",
    ["Accept, craft, then mark it done; the mail helper attaches the item when you write to them."] =
      "Accepte, crafte, puis marque Terminé; l'aide au courrier attache l'objet quand tu lui écris.",
    ["Click a recipe in a group member's Can craft tab to ask for it. Delivered the next time you are both online."] =
      "Clique une recette dans l'onglet Peut crafter d'un membre pour la demander. Livrée la prochaine fois que vous êtes en ligne ensemble.",
    ["pending"] =
      "en attente",
    ["accepted"] =
      "acceptée",
    ["declined"] =
      "refusée",
    ["done"] =
      "terminée",
    ["cancelled"] =
      "annulée",
    ["(by mail)"] =
      "(par courrier)",
    ["Request mail ready: check it and click Send."] =
      "Courrier de demande prêt : vérifie-le et clique Envoyer.",
    ["By mail"] =
      "Par courrier",
    ["Craft requests by mail too: for players who are never online at the same time (you send the mail yourself, 30c postage)."] =
      "Demandes de craft aussi par courrier : pour les joueurs jamais en ligne en même temps (tu envoies le courrier toi-même, 30 pc de port).",
    ["other profession"] = "autre profession",
    ["Routes"] =
      "Routes",
    ["Learning recipes"] =
      "Apprendre les recettes",
    ["Hover a Learn line for its trainers, vendors and drops; click it for a TomTom waypoint (with Questie installed for positions)."] =
      "Survole une ligne Apprendre pour ses maîtres, vendeurs et drops; clique-la pour un point TomTom (avec Questie pour les positions).",
    ["Craft queue"] =
      "File de craft",
    ["In the step panel: the crafts of this step or of the whole milestone, what your bags allow, and Craft next (one batch per click, the game needs a click per craft)."] =
      "Dans le panneau d'étape : les crafts de l'étape ou du palier, ce que tes sacs permettent, et Crafter le suivant (un lot par clic, le jeu exige un clic par craft).",
    ["Click a recipe in a group member's Can craft tab to ask for it. Answer what you are asked in Craft requests. Requests reach the other player the next time you are both online (or by mail, if turned on in Manage group)."] =
      "Clique une recette dans l'onglet Peut crafter d'un membre pour la demander. Réponds aux demandes dans Demandes de craft. Elles arrivent la prochaine fois que vous êtes en ligne ensemble (ou par courrier, si activé dans Gérer le groupe).",
    ["%s: mats ready"] =
      "%s : mats prêts",
    ["Your bags hold everything for %dx %s."] =
      "Tes sacs contiennent tout pour %dx %s.",
    ["Cooldown ready: %s"] =
      "Cooldown prêt : %s",
    ["on %s"] =
      "sur %s",
    ["+%d with Pawn"] =
      "+%d avec Pawn",
    ["+%d item levels"] =
      "+%d niveaux d'objet",
    ["%s can craft an upgrade for you"] =
      "%s peut crafter un upgrade pour toi",
    ["Ask for it"] =
      "Le demander",
    ["Not interested"] =
      "Pas intéressé",
    ["New craft request"] =
      "Nouvelle demande de craft",
    ["Open"] =
      "Ouvrir",
    ["Alerts"] =
      "Alertes",
    ["A chat line and a short notice at the top of the screen."] =
      "Une ligne dans le chat et un court avis en haut de l'écran.",
    ["Your bags hold the mats for your next craft."] =
      "Tes sacs ont les mats pour ton prochain craft.",
    ["30 minutes before a profession cooldown is ready (only if the notice above is on)."] =
      "30 minutes avant qu'un cooldown de profession soit prêt (seulement si l'avis ci-dessus est activé).",
    ["A profession cooldown is ready on one of your characters."] =
      "Un cooldown de profession est prêt sur un de tes persos.",
    ["A craft request arrives or changes."] =
      "Une demande de craft arrive ou change.",
    ["A group member can craft an upgrade for you (off by default)."] =
      "Un membre du groupe peut crafter un upgrade pour toi (désactivé par défaut).",
    ["visited"] = "visité",
    ["Next rank: %s (%d to %d)"] =
      "Prochain rang : %s (%d à %d)",
    ["Journeyman"] =
      "Compagnon",
    ["Expert"] =
      "Expert",
    ["Artisan"] =
      "Artisan",
    ["Master"] =
      "Maître",
    ["skill %d"] =
      "compétence %d",
    ["level %d"] =
      "niveau %d",
    ["sold by %s"] =
      "vendu par %s",
    ["or at the AH (~%s)"] =
      "ou à l'HV (~%s)",
    ["or at the AH"] =
      "ou à l'HV",
    ["At the cap (%d)."] =
      "Au maximum (%d).",
    ["Looking for the quest in Questie..."] =
      "Recherche de la quête dans Questie...",
    ["This rank comes from a quest (install Questie to find it)."] =
      "Ce rang s'obtient par une quête (installe Questie pour la trouver).",
    ["starts at %s"] =
      "commence chez %s",
    ["Quest: %s"] =
      "Quête : %s",
    ["Quests that need %d in this skill; the rank quest is among them."] =
      "Quêtes qui demandent %d dans cette compétence; la quête de rang en fait partie.",
    ["Click: waypoint to the quest giver."] =
      "Clic : point de passage vers le donneur de quête.",
    ["Shopping list"] =
      "Liste d'achat",
    ["Full plan"] =
      "Plan complet",
    ["Reading the recipes of this profession..."] =
      "Lecture des recettes de cette profession...",
    ["%d%% chance per craft (%s)"] =
      "%d%% de chance par craft (%s)",
    ["Step panel: off"] =
      "Panneau d'étape : désactivé",
    ["Step panel: on (shown with the profession window)"] =
      "Panneau d'étape : activé (affiché avec la fenêtre de profession)",
    ["Keep for your group"] =
      "À garder pour ton groupe",
    ["%s: %d for %s"] =
      "%s : %d pour %s",
    ["and %d more"] =
      "et %d autres",
    ["You sold %s"] =
      "Tu as vendu %s",
    ["Buy back"] =
      "Racheter",
    ["you"] =
      "toi",
    ["At a merchant or the auction house: items in your bags that your group needs."] =
      "Chez un marchand ou à l'hôtel des ventes : les objets de tes sacs dont ton groupe a besoin.",
    ["Next rank"] =
      "Prochain rang",
    ["At the skill cap: the Expert book (vendor or AH), the Artisan quest found in Questie (click for a waypoint to its giver), or the trainer."] =
      "Au maximum de compétence : le livre Expert (marchand ou HV), la quête Artisan trouvée dans Questie (clic : point vers son donneur) ou le maître.",
    ["Mats ready, profession cooldowns ready on any of your characters, craft requests, items your group needs when you open a merchant or the AH (with Buy back after a sale), and opt-in upgrades. Each one can be turned off in Manage group."] =
      "Mats prêts, cooldowns de métier prêts sur n'importe quel perso, requêtes de craft, objets dont ton groupe a besoin quand tu ouvres un marchand ou l'HV (avec Racheter après une vente), et améliorations (au choix). Chacune se désactive dans Gérer le groupe.",
    ["TSM or Auctionator (prices), Questie (positions), TomTom (waypoints), Pawn (upgrades for each class and spec). All optional."] =
      "TSM ou Auctionator (prix), Questie (positions), TomTom (points de passage), Pawn (améliorations pour chaque classe et spé). Tous optionnels.",
    -- Group plan
    ["Spare"] =
      "Surplus",
    ["Group plan"] =
      "Plan du groupe",
    ["What the group still needs, what it already holds, and who farms what."] =
      "Ce qui manque encore au groupe, ce qu'il possède déjà, et qui farme quoi.",
    ["Objective:"] =
      "Objectif :",
    ["Lowest group cost"] =
      "Coût de groupe minimal",
    ["Market value"] =
      "Valeur marchande",
    ["Least gold spent by the group: stock already held in the group counts as free."] =
      "Le moins d'or dépensé par le groupe : le stock déjà présent dans le groupe compte comme gratuit.",
    ["Every material at its market value, as if each character were alone."] =
      "Chaque matériau à sa valeur marchande, comme si chaque perso était seul.",
    ["Material"] =
      "Matériau",
    ["Needed"] =
      "Besoin",
    ["To get"] =
      "À obtenir",
    ["Est. cost"] =
      "Coût est.",
    ["Farming"] =
      "Farm",
    ["Farmed by %s"] =
      "Farmé par %s",
    ["Drop"] =
      "Abandonner",
    ["I'll farm it"] =
      "Je m'en charge",
    ["Estimated cost for the group: %s"] =
      "Coût estimé pour le groupe : %s",
    ["Estimated cost for the group: at least %s (some items have no price)."] =
      "Coût estimé pour le groupe : au moins %s (certains objets n'ont pas de prix).",
    ["Estimated cost for the group: unknown (TSM or Auctionator give AH prices)."] =
      "Coût estimé pour le groupe : inconnu (TSM ou Auctionator donnent les prix de l'HV).",
    ["%d %s needed for %s. Do you want to farm them?"] =
      "%d %s nécessaires pour %s. Veux-tu les farmer ?",
    ["Farming done: %s"] =
      "Farm terminé : %s",
    ["Give them from You can give in the Group view, or by mail."] =
      "Donne-les depuis Tu peux donner dans la vue Groupe, ou par courrier.",
    ["Show the farming tracker (your farming assignments from the Group plan)."] =
      "Afficher le suivi de farm (tes farms du Plan du groupe).",
    ["Plans count stock already held in the group as free (or every mat at market value: Manage group > Options). The Group plan view lists what the group still needs and its cost; take a material with I'll farm it and a small tracker follows your progress."] =
      "Les plans comptent le stock déjà présent dans le groupe comme gratuit (ou chaque mat à sa valeur marchande : Gérer le groupe > Options). La vue Plan du groupe liste ce qui manque encore au groupe et son coût ; prends un matériau avec Je m'en charge et un petit suivi montre ta progression.",
    ["Guild directory"] =
      "Annuaire de guilde",
    ["%d crafter"] =
      "%d artisan",
    ["%d crafters"] =
      "%d artisans",
    ["Right box: list the character in the guild directory (professions and recipes only, sent to your guild)."] =
      "Case de droite : inscrire le perso dans l'annuaire de guilde (professions et recettes seulement, envoyées à ta guilde).",
    ["List in guild directory"] =
      "Inscrire dans l'annuaire de guilde",
    ["Opt-in, per character: List in guild directory in Manage group (or /comrade list) sends its professions and recipes to guildmates who use ComradeCraft. Search who can craft an item, whisper them, or ask for the craft if they are in your group. Item tooltips name up to 3 guild crafters."] =
      "Facultatif, perso par perso : Inscrire dans l'annuaire de guilde, dans Gérer le groupe (ou /comrade list), envoie ses professions et ses recettes aux membres de ta guilde qui utilisent ComradeCraft. Cherche qui peut crafter un objet, chuchote-lui, ou demande-lui le craft s'il est dans ton groupe. Les infobulles d'objets citent jusqu'à 3 artisans de la guilde.",
    ["Whisper"] =
      "Chuchoter",
    ["Nobody is listed yet. The directory is opt-in: each player lists their own characters in Manage group (List in guild directory) or with /comrade list."] =
      "Personne n'est inscrit pour l'instant. L'annuaire est facultatif : chaque joueur inscrit ses propres persos dans Gérer le groupe (Inscrire dans l'annuaire de guilde) ou avec /comrade list.",
    ["Type a product or recipe name in the search box."] =
      "Tape le nom d'un objet ou d'une recette dans la recherche.",
    ["No crafter found."] =
      "Aucun artisan trouvé.",
    ["... and %d more"] =
      "... et %d de plus",
    ["Who in your guild can craft what. Each player lists their own characters (opt-in)."] =
      "Qui dans ta guilde peut crafter quoi. Chaque joueur choisit d'y inscrire ses propres persos.",
    ["Guild crafters: %s"] =
      "Artisans de la guilde : %s",
    ["%s is listed in the guild directory"] =
      "%s est inscrit dans l'annuaire de guilde",
    ["%s is no longer listed in the guild directory"] =
      "%s n'est plus inscrit dans l'annuaire de guilde",
    ["You are not in a guild: the entry is sent once you are."] =
      "Tu n'es pas dans une guilde : l'inscription partira dès que tu en auras une.",
    ["directory: %d characters listed. /comrade directory TEXT searches them."] =
      "annuaire : %d persos inscrits. /comrade directory TEXTE pour y chercher.",
    ["directory: no crafter for %s"] =
      "annuaire : aucun artisan pour %s",
    -- UI polish, bags, mail & friends
    ["%d item"] = "%d objet",
    ["%d items"] = "%d objets",
    ["Add %s"] = "Ajouter %s",
    ["Add target"] = "Ajouter cible",
    ["Cancel"] = "Annuler",
    ["Click a member to highlight their items."] = "Clique un membre pour surligner ses objets.",
    ["Click to select recipient and highlight needed items in your bags."] =
      "Clique pour choisir ce destinataire et surligner ses besoins dans tes sacs.",
    ["Collapse all"] = "Tout replier",
    ["ComradeCraft: Add to group"] = "ComradeCraft : Ajouter au groupe",
    ["Expand all"] = "Tout déplier",
    ["Filter recipes..."] = "Filtrer les recettes...",
    ["Search stock or crafters..."] = "Chercher stock ou artisans...",
    ["For %s"] = "Pour %s",
    ["Friend"] = "Ami",
    ["Guild"] = "Guilde",
    ["Highlight items for your group in your bags (and focus a recipient's items when mailing)."] =
      "Surligner dans tes sacs les objets utiles au groupe (et cibler ceux du destinataire à la boîte aux lettres).",
    ["Highlighted in your bags"] = "Surligné dans tes sacs",
    ["Nothing to send from your bags."] = "Rien à envoyer depuis tes sacs.",
    ["Online in your party, friends or guild:"] = "En ligne dans ton groupe, tes amis ou ta guilde :",
    ["Party"] = "Groupe",
    ["Ready to send from your bags"] = "Prêt à envoyer depuis tes sacs",
    ["Retry"] = "Relancer",
    ["Search guild crafters..."] = "Chercher dans la guilde...",
    ["Send x%d to %s"] = "Envoyer x%d à %s",
    ["Send x%d to %s (%s)"] = "Envoyer x%d à %s (%s)",
    ["To send from your bags: %s"] = "À envoyer de tes sacs : %s",
    ["You cannot add yourself."] = "Tu ne peux pas t'ajouter toi-même.",
    ["craft request"] = "demande de craft",
    ["waiting for reply"] = "en attente de réponse",
    ["Share all"] = "Tout partager",
    ["Unshare all"] = "Tout retirer",
    ["Automatically share new characters on this account"] =
      "Partager automatiquement les nouveaux persos de ce compte",
    ["All characters (%d) are now shared with your group"] =
      "Tous tes persos (%d) sont maintenant partagés avec ton groupe",
    ["No character is shared anymore"] = "Plus aucun perso n'est partagé",
    ["%s requires higher %s skill; skipped for waypoints until you level up."] =
      "%s demande un niveau plus élevé en %s ; ignoré pour les repères tant que tu ne montes pas.",
    ["Right-click: skip this recipe and recalculate."] =
      "Clic droit : ignorer cette recette et recalculer.",
    ["Reset skipped (%d)"] = "Réafficher ignorées (%d)",
    -- Trade, Merchant, Wishlist, Cooldowns & UI rework
    ["%d tracked"] = "%d suivi(s)",
    ["%s wants to join your group"] = "%s veut rejoindre ton groupe",
    ["Accept to share your checked characters with them."] =
      "Accepte pour partager tes persos cochés avec ce joueur.",
    ["Add to wishlist"] = "Ajouter à la liste",
    ["All materials are in your bags."] = "Tous les matériaux sont dans tes sacs.",
    ["Buy plan reagents (%s)"] = "Acheter les réactifs (%s)",
    ["Click to sync now with your group."] = "Clique pour synchroniser maintenant avec ton groupe.",
    ["Compare routes"] = "Comparer les routes",
    ["Craft"] = "Crafter",
    ["Disenchant"] = "Désenchantement",
    ["For who:"] = "Pour qui :",
    ["Group cooldowns"] = "Temps de recharge du groupe",
    ["Hide route comparison"] = "Masquer la comparaison",
    ["Ignore"] = "Ignorer",
    ["Materials"] = "Matériaux",
    ["No craft pinned yet. Right-click any recipe in your Can craft tab to add it here, track its materials and get notified when ready."] =
      "Aucun craft épinglé. Fais clic droit sur une recette dans Peut crafter pour l'ajouter ici, suivre ses matériaux et être prévenu quand c'est prêt.",
    ["No disenchantable items in your bags."] = "Aucun objet désenchantable dans tes sacs.",
    ["Not enough gold (%s needed)."] = "Pas assez d'or (%s requis).",
    ["Note (optional):"] = "Note (optionnel) :",
    ["Overview"] = "Résumé",
    ["Pin"] = "Épingler",
    ["Pin on screen"] = "Épingler à l'écran",
    ["Pinned crafts to track materials for yourself or friends."] =
      "Crafts épinglés pour suivre les matériaux, pour toi ou tes amis.",
    ["Place needed items"] = "Déposer ses besoins",
    ["Plan reagents"] = "Réactifs du plan",
    ["Quantity:"] = "Quantité :",
    ["Ready"] = "Prêt",
    ["Ready (some mats in bank/mail)"] = "Prêt (mats en banque/courrier)",
    ["Ready to craft!"] = "Prêt à crafter !",
    ["Right-click: add to Wishlist."] = "Clic droit : ajouter à la liste de souhaits.",
    ["Show the wishlist tracker on screen (pinned crafts)."] =
      "Afficher le suivi des crafts épinglés à l'écran.",
    ["Trade window is full (%d slots)."] = "Fenêtre d'échange pleine (%d emplacements).",
    ["Unpin"] = "Détacher",
    ["Wishlist"] = "À crafter",
    ["Wishlist ready: %dx %s"] = "Prêt à crafter : %dx %s",
    ["none pinned"] = "aucun épinglé",
    -- Synergies, Audit, Loot, AH Panel, Buy vs Farm
    ["%d small bags (min %d slots) -> %s (%d slots)"] = "%d petits sacs (min %d pl.) -> %s (%d pl.)",
    ["%s can craft %dx %s from group's %s for %s"] = "%s peut crafter %dx %s avec %s du groupe pour %s",
    ["Advice"] = "Conseil",
    ["Back"] = "Dos",
    ["Buy"] = "Acheter",
    ["Buy/Farm"] = "Achat/Farm",
    ["Chest"] = "Torse",
    ["Click an item to search it."] = "Clique un objet pour le chercher.",
    ["Click: search in Auction House."] = "Clic : chercher à l'Hôtel des Ventes.",
    ["Click: waypoint to farm spot."] = "Clic : repère vers la zone de farm.",
    ["Cross-profession links between your group's active plans."] =
      "Synergies inter-métiers entre les plans actifs du groupe.",
    ["Disenchant %dx %s (%s)"] = "Désenchanter %dx %s (%s)",
    ["Disenchant for your enchanting plan"] = "Désenchanter pour ton plan d'enchantement",
    ["Everyone's bags, enchants and gear are up to date."] =
      "Les sacs, enchantements et équipements du groupe sont à jour.",
    ["Farm"] = "Farmer",
    ["Farm %s: %s (%s %d, %d)"] = "Farmer %s : %s (%s %d, %d)",
    ["Farm spot"] = "Zone de farm",
    ["Feet"] = "Pieds",
    ["Gear"] = "Équipement",
    ["Gold: %s"] = "Or : %s",
    ["Group synergies"] = "Synergies du groupe",
    ["Group upgrades"] = "Améliorations du groupe",
    ["Hands"] = "Mains",
    ["Known by %s"] = "Connu par %s",
    ["Loot roll: %s - needed now by %s"] = "Butin : %s - requis maintenant par %s",
    ["Loot roll: %s - unknown by %s"] = "Butin : %s - inconnu de %s",
    ["No known farm location for %s."] = "Aucune zone de farm connue pour %s.",
    ["Send %dx %s to %s to disenchant (%s)"] = "Envoyer %dx %s à %s pour désenchanter (%s)",
    ["Send to %s to disenchant"] = "Envoyer à %s pour désenchanter",
    ["Shield"] = "Bouclier",
    ["Small bags, unenchanted gear and craftable upgrades your group can make."] =
      "Petits sacs, pièces non enchantées et améliorations craftables par le groupe.",
    ["To buy at the AH"] = "À acheter à l'HV",
    ["Total: %s (you have %s)"] = "Total : %s (tu as %s)",
    ["Unenchanted %s -> %s"] = "%s non enchanté -> %s",
    ["Unknown by %s (%s %d/%d)"] = "Inconnu de %s (%s %d/%d)",
    ["Upgrades"] = "Améliorations",
    ["Vendor"] = "Vendeur",
    ["Waypoint: %s (%s %d, %d)"] = "Repère : %s (%s %d, %d)",
    ["Wrist"] = "Poignets",
    ["Your gold: %s"] = "Ton or : %s",
    ["by %s"] = "par %s",
    ["by %s (guild)"] = "par %s (guilde)",
    ["can learn now"] = "apprenable maintenant",
    ["needs skill %d"] = "requiert %d",
    -- GearScore & Craftable BiS
    ["+%d score"] = "+%d score",
    ["Head"] = "Tête",
    ["Neck"] = "Cou",
    ["Shoulder"] = "Épaules",
    ["Waist"] = "Taille",
    ["Legs"] = "Jambes",
    ["Finger"] = "Doigt",
    ["Trinket"] = "Bijou",
    ["Off-Hand"] = "Main gauche",
    ["Ranged"] = "À distance",
    ["Spec: %s"] = "Spé : %s",
    ["Spec set to %s."] = "Spé réglée sur %s.",
    ["Unknown spec. Available: %s"] = "Spé inconnue. Disponibles : %s",
    ["Crafts upgrade for: %s"] = "Craft une amélioration pour : %s",
    ["Useful enchant for: %s"] = "Enchant utile pour : %s",
    ["Leveling plan"] = "Plan de leveling",
    ["Upgrade for %s (%s)"] = "Amélioration pour %s (%s)",
    ["Good enchant for %s"] = "Bon enchant pour %s",
    ["Click to train."] = "Clic : apprendre.",
    ["Recommended recipes"] = "Recettes recommandées",
    ["mats ready"] = "mats prêts",
    ["Soon (+1-4 lvl)"] = "Bientôt (+1-4 niv.)",
    ["Consumables"] = "Consommables",
    ["Patterns to hunt"] = "Patrons à chasser",
    ["Waypoint"] = "Repère",
    ["Group materials:"] = "Composants du groupe :",
    ["%d mobs"] = "%d mobs",
    ["1 mob"] = "1 mob",
    ["in bank"] = "en banque",
    ["In bank (retrieve first)"] = "En banque (à retirer d'abord)",
    ["Full name (First Last) required for %s: log them in once or type their full name first."] =
      "Nom complet (Prénom Nom) requis pour %s : reconnecte ce perso une fois ou tape son nom complet d'abord.",
    ["Withdraw from bank"] = "Retirer de la banque",
    ["Withdraw needed"] = "Retirer le nécessaire",
    ["Click an item to withdraw it."] = "Clique un objet pour le retirer.",
    ["Your bags are full."] = "Tes sacs sont pleins.",
    ["For your plan"] = "Pour ton plan",
    ["To send to %s"] = "À envoyer à %s",
    ["Right-click: %dx %s -> %dx %s"] = "Clic droit : %dx %s -> %dx %s",
    ["BoE patterns"] = "Patrons LqE",
    ["Share in chat"] = "Partager (/g)",
    ["Shared bank alt"] = "Alt banque partagé",
    ["Shared bank alt: all items on this character (bags, bank, mail) appear as available to your group, and members can request them via the addon."] =
      "Alt banque partagé : toutes les ressources sur ce perso (sacs, banque, courrier) apparaissent comme disponibles pour ton groupe, et chacun peut les demander via l'addon.",
    ["Bank"] = "Banque",
    ["Ask %s for %s"] = "Demander à %s : %s",
    ["%s asks %s for %dx %s."] = "%s demande à %s : %dx %s.",
    ["Request"] = "Demander",
    ["No items stored yet."] = "Aucun objet stocké pour l'instant.",
    ["Filter items..."] = "Filtrer les objets...",
    ["Your group's skill levels, synergies, items you can give, and active cooldowns."] = "Niveaux de métiers du groupe, synergies, objets à donner et temps de recharge actifs.",
    ["All materials your group still needs, sorted by urgency. Type to find who can craft something."] = "Tous les composants dont le groupe a encore besoin, triés par urgence. Tape pour trouver qui peut crafter un objet.",
    ["Craftable BiS gear, enchants, consumables, small bags, and patterns to hunt for each member."] = "Équipement BiS craftable, enchants, consommables, petits sacs et patrons à chasser pour chaque membre.",
    ["Green items in your bags: keep for enchants or upgrades, sell on the AH, or disenchant."] = "Objets verts dans tes sacs : garder pour un enchant ou une amélioration, vendre à l'HV ou désenchanter.",
    ["Left: Group overview, Materials, Craftable BiS Upgrades, Wishlist, Requests, and every character in your group."] = "À gauche : Vue d'ensemble, Matériaux, Améliorations BiS, Wishlist, Demandes et chaque perso de ton groupe.",
    ["Bags highlight items your group needs; helper panels dock at Mail, Bank, Trade, Merchant, AH, and Trainers."] = "Tes sacs surlignent ce dont le groupe a besoin ; des panneaux d'aide s'ancrent à la Malle, Banque, Échange, Marchand, HV et Maîtres.",
    ["Nothing is shared yet. Here, in Manage group, check characters to share (or flag a Shared bank alt), then add friends below. Mutually added peers relay updates automatically."] = "Rien n'est encore partagé. Ici, coche les persos à partager (ou un Alt banque partagé), puis ajoute tes amis ci-dessous. Les membres mutuels relaient les mises à jour automatiquement.",
    ["Reserved %dx %s for %s."] = "Réservé : %dx %s pour %s.",
    ["Reservation removed for %s."] = "Réservation retirée pour %s.",
    ["Reserve for..."] = "Réserver pour...",
    ["Unlock reservation"] = "Déverrouiller la réservation",
    ["Usage: /comrade reserve [Item] Name [qty]"] = "Usage : /comrade reserve [Objet] Nom [qté]",
    ["Usage: /comrade unreserve [Item]"] = "Usage : /comrade unreserve [Objet]",
    ["Reserved for %s"] = "Réservé pour %s",
    ["Reserved for %s (x%d) - Alt+Right-click to unlock"] = "Réservé pour %s (x%d) - Alt+Clic droit pour libérer",
    ["Reserved for you by %s (x%d)"] = "Réservé pour toi par %s (x%d)",
    ["Reserved"] = "Réservé",
    ["Favorite"] = "Favori",
    ["Unstar"] = "Retirer",
    ["Farming for you"] = "En cours de farm pour toi",
    ["Filter characters..."] = "Filtrer les persos...",
    ["by %s (you)"] = "par %s (toi)",
    ["crafting"] = "en cours",
    ["shipped"] = "envoyé",
    ["Crafting"] = "En cours",
    ["Shipped"] = "Envoyé",
    ["Ready to craft"] = "Prêt à crafter",
    ["Ready to ship"] = "Prêt à envoyer",
    ["Missing %s"] = "Manque %s",
    ["Missing %d"] = "Manque %d",
    ["Reserved for you"] = "Réservé pour toi",
    ["Your reserved items"] = "Tes objets réservés",
    ["Unlock"] = "Libérer",
    ["reserved"] = "réservé",
    ["Click: reserve for %s."] = "Clic : réserver pour %s.",
    ["Click: request from %s [Bank]."] = "Clic : demander à %s [Banque].",
    ["Favorites"] = "Favoris",
    ["My characters"] = "Mes persos",
    ["Group members"] = "Membres du groupe",
    ["%d farming"] = "%d en farm",
    ["Auto-marked request %dx %s as shipped."] = "Demande %dx %s marquée automatiquement comme envoyée.",
    ["Alt+Right-click any bag item to reserve/lock it for a friend before mailing."] = "Alt+Clic droit sur un objet des sacs pour le réserver/verrouiller pour un ami avant l'envoi.",
    ["Item reservations"] = "Réservations d'objets",
    ["  %s: %d crafts, %d points (expected %.1f)%s"] = "  %s : %d crafts, %d points (attendu %.1f)%s",
    ["Add friends"] = "Ajouter des amis",
    ["All window and tracker positions reset."] = "Toutes les positions de fenêtres et suivis ont été réinitialisées.",
    ["Auction House panel"] = "Panneau Hôtel des Ventes",
    ["Bank panel"] = "Panneau Banque",
    ["Browse Can craft"] = "Voir Peut crafter",
    ["Browse Upgrades"] = "Voir Améliorations",
    ["Companion panels"] = "Panneaux latéraux",
    ["Configure companion panels, UI scale, sounds, and window positions."] = "Configure les panneaux latéraux, l'échelle de l'interface, les sons et la position des fenêtres.",
    ["Crafts logged by you and your group automatically calibrate skill-up chances for WoW Forever."] = "Les crafts enregistrés par toi et ton groupe calibrent automatiquement les chances de gain pour WoW Forever.",
    ["Each step says what to learn at the trainer, what to craft first (bolts, bars...) and how many. Click a line to open the recipe, Shift+click to link it. Colors: orange always gives a point, yellow usually, green rarely, grey never."] = "Chaque étape indique quoi apprendre chez le maître, quoi crafter d'abord (rouleaux, barres...) et combien. Clic pour ouvrir la recette, Maj+clic pour la lier. Couleurs : orange donne toujours un point, jaune souvent, vert rarement, gris jamais.",
    ["Interface"] = "Interface",
    ["Known recipes. Right-click to pin to Wishlist, or click a friend's recipe to request it."] = "Recettes connues. Clic droit pour épingler dans À crafter, ou clic sur la recette d'un ami pour la demander.",
    ["Learn from a trainer of this profession (requires skill %d, level %d)."] = "À apprendre chez un maître de ce métier (requiert %d en métier, niveau %d).",
    ["Left-click: open window  |  Right-click: options"] = "Clic gauche : ouvrir la fenêtre  |  Clic droit : options",
    ["List my character"] = "Inscrire mon perso",
    ["Mailbox panel"] = "Panneau Boîte aux lettres",
    ["Merchant panel"] = "Panneau Marchand",
    ["No friends in your group yet. Add guildmates or friends to share mats and upgrades."] = "Aucun ami dans ton groupe pour l'instant. Ajoute des amis ou membres de guilde pour partager composants et améliorations.",
    ["Open ComradeCraft"] = "Ouvrir ComradeCraft",
    ["Play sound notifications"] = "Jouer les notifications sonores",
    ["Reset window positions"] = "Réinitialiser les positions",
    ["Show minimap button"] = "Afficher le bouton de minicarte",
    ["Step-by-step profession leveling route, cost comparison, and trainer guide."] = "Route de leveling étape par étape, comparaison des coûts et guide des maîtres.",
    ["Sync: %d players in the group, %d suggested."] = "Sync : %d joueurs dans le groupe, %d suggérés.",
    ["Toggle ComradeCraft"] = "Afficher / masquer ComradeCraft",
    ["Trade panel"] = "Panneau Échange",
    ["Trainer panel"] = "Panneau Maître de métier",
    ["Window scale"] = "Échelle de la fenêtre",
    ["AH ~%s"] = "HV ~%s",
    ["For"] = "Pour",
    ["Important unlearned patterns to buy or farm for yourself and your group (with drop rate and waypoints)."] = "Patrons importants non appris à acheter ou farmer pour toi et ton groupe (taux de drop et repères).",
    ["No unlearned upgrade patterns found for this character right now."] = "Aucun patron d'amélioration non appris trouvé pour ce perso pour l'instant.",
    ["Patterns"] = "Patrons",
    ["Valuable unlearned patterns for yourself and your group: where to buy or farm them, drop rate when known, and 1-click waypoints."] = "Patrons non appris utiles pour toi et ton groupe : où les acheter ou farmer, taux de drop quand connu et repères en 1 clic.",
    ["Bargains"] = "Aubaines",
    ["Deals"] = "Deals",
    ["Group needs spotted below market price."] = "Besoins du groupe repérés sous le prix du marché.",
    ["Character"] = "Personnage",
    ["Slot"] = "Emplacement",
    ["Group by:"] = "Grouper par :",
    ["Enchants"] = "Enchantements",
    ["Bags"] = "Sacs",
    ["Claim CD"] = "Réserver CD",
    ["Estimated net profit and 1-click Claim CD for your group's long cooldowns."] = "Profit net estimé et réservation 1-clic pour les longs temps de recharge du groupe.",
    ["Craft chain planned (%d steps for %s)."] = "Chaîne de craft planifiée (%d étapes pour %s).",
    ["Multi-profession craft chain"] = "Chaîne de craft multi-métiers",
    ["Plan chain (%d)"] = "Chaîne (%d)",
    ["Forever P2P DB: %d recipe bounds, %d vendors, %d drops (from %d peers)."] = "Base Forever P2P : %d seuils, %d vendeurs, %d drops (de %d pairs).",
    ["In %s (%d finds):"] = "Dans %s (%d trouvailles) :",
    ["In %s: %s"] = "Dans %s : %s",
    ["Nothing specific for your group found in %s."] = "Rien de particulier pour le groupe trouvé dans %s.",
    ["world drop"] = "drop mondial",
    ["world drop - here (%s)"] = "drop mondial - ici (%s)",
    ["world drop - near %s"] = "drop mondial - près de %s",
    ["%d bounds  |  %d custom recipes  |  %d disenchants  |  %d vendors  |  %d drops  (%d peers)"] = "%d seuils  |  %d recettes custom  |  %d désenchantements  |  %d vendeurs  |  %d drops  (%d pairs)",
    ["%d in transit"] = "%d en transit",
    ["Accepted craft requests & pinned wishlist for this profession."] = "Requêtes acceptées et liste de souhaits épinglée pour ce métier.",
    ["Already mailed between group accounts — counted as on the way so nobody double-sends."] = "Déjà envoyé entre comptes du groupe — compté en route pour éviter les doublons.",
    ["Applied craft kit \"%s\" (x%d)."] = "Kit de craft \"%s\" appliqué (x%d).",
    ["Apply x1"] = "Appliquer x1",
    ["Apply x5"] = "Appliquer x5",
    ["Click to open recipe (trade slot 7)"] = "Clic : ouvrir la recette (slot échange 7)",
    ["Click to open this enchant for the trade slot."] = "Clique pour ouvrir cet enchantement pour le slot d'échange.",
    ["Craft kits"] = "Kits de craft",
    ["Craft request (%s)"] = "Requête de craft (%s)",
    ["Deliver to %s"] = "Livrer à %s",
    ["Enchant auto-completes request on trade"] = "L'enchantement valide la requête à l'échange",
    ["Forever P2P database"] = "Base P2P WoW Forever",
    ["In group stock: \"%s\""] = "En stock dans le groupe : \"%s\"",
    ["In transit"] = "En transit",
    ["In transit (1h mail)"] = "En transit (courrier 1h)",
    ["Next: %s (%d left)"] = "Suivant : %s (%d rest.)",
    ["Observed WoW Forever recipe bounds, custom recipes, disenchants, vendors and drops shared automatically."] = "Seuils Forever, recettes custom, désenchantements, vendeurs et drops partagés automatiquement.",
    ["Orders (%d)"] = "Commandes (%d)",
    ["Reserved by %s"] = "Réservé par %s",
    ["Reusable craft bundles (raid, dungeon, reroll) — apply in 1 click."] = "Packs de craft réutilisables (raid, donjon, reroll) — applique en 1 clic.",
    ["Save as kit"] = "Sauver en kit",
    ["Save current wishlist as a reusable kit"] = "Sauvegarder cette liste en kit réutilisable",
    ["Save kit"] = "Sauver kit",
    ["Saved craft kit \"%s\" (%d recipes)."] = "Kit de craft \"%s\" sauvegardé (%d recettes).",
    ["Sent %d/%d"] = "Envoyé %d/%d",
    ["Sent %d/%d %s."] = "Envoyé %d/%d %s.",
    ["Share now"] = "Partager",
    ["Step %d/%d"] = "Étape %d/%d",
    ["Waiting previous step"] = "Attend l'étape précédente",
    ["Wishlist completed: %s"] = "Liste de souhaits terminée : %s",
    ["measured"] = "mesuré",
    -- Target skill (Plan tab)
    ["Coming from disenchanting, not to buy: %s"] =
      "Viendra du désenchantement, pas à acheter : %s",
    ["Simplest"] =
      "Plus simple",
    ["Fewer recipe switches, fewer different mats, fewer recipes to fetch, for a little more gold."] =
      "Moins de changements de recette, moins de mats différents, moins de recettes à aller chercher, pour un peu plus d'or.",
    ["Steps"] =
      "Étapes",
    ["Different mats to buy"] =
      "Mats différents à acheter",
    ["Each character picks Cheapest (least spent on mats), Simplest (a little more gold for fewer recipes and mats) or Profitable (products sold back). The milestone table compares them: mats, what the products bring back (merchant, disenchant or AH) and the net cost."] =
      "Chaque perso choisit Moins chère (le moins dépensé en mats), Plus simple (un peu plus d'or pour moins de recettes et de mats) ou Rentable (produits revendus). Le tableau par palier les compare : mats, ce que rapportent les produits (marchand, désenchantement ou HV) et le coût net.",
    ["Not listed? %s instead (%s)"] = "Pas en vente ? %s à la place (%s)",
    ["same cost"] = "même coût",
    ["only to %d"] = "seulement jusqu'à %d",
    ["Click at the auction house: search it. Not listed: the plan drops it for a day."] = "Clic à l'hôtel des ventes : la rechercher. Absente : le plan l'écarte pour une journée.",
    ["Click: buy %dx (%s)"] = "Clic : acheter %dx (%s)",
    ["Nothing sent: already shared recently, or nothing to share yet."] = "Rien d'envoyé : déjà partagé récemment, ou rien à partager pour l'instant.",
    ["Price mats (%d/%d)"] = "Chiffrer les mats (%d/%d)",
    ["Mats priced (%d/%d)"] = "Mats chiffrés (%d/%d)",
    ["Each click searches the next material without a price."] = "Chaque clic cherche le prochain matériau sans prix.",
    ["Deposit later mats"] = "Déposer les compos de plus tard",
    ["Needed at skill %d"] = "Requis au niveau %d",
    ["Needed later"] = "Requis plus tard",
    ["Your bank is full."] = "Ta banque est pleine.",
    ["cost %s"] = "coût %s",
    ["resale %s"] = "revente %s",
    ["%s says it is a character of %s: accept or refuse it in Manage group."] = "%s dit être un perso de %s : accepte-le ou refuse-le dans Gérer le groupe.",
    ["Forget"] = "Oublier",
    ["%s says it is one of their characters."] = "%s dit être un de ses persos.",
    ["Refuse"] = "Refuser",
    ["auction house"] = "hôtel des ventes",
    ["Queued %dx %s: open the profession window and click Craft next."] = "%dx %s en file : ouvre la fenêtre du métier et clique sur Fabriquer la suite.",
    ["Restock: %s"] = "Réappro : %s",
    ["Restock"] = "Réappro",
    ["Queue"] = "File",
    ["No risk: sell to a merchant"] = "Sans risque : revendre au marchand",
    ["net %s per craft at a merchant"] = "net %s par craft chez un marchand",
    ["Auctionator shopping list ready: %s (%d items)."] = "Liste d'achat Auctionator prête : %s (%d objets).",
    ["once per cooldown"] = "une fois par temps de recharge",
    ["Cooldown goldmakers"] = "Crafts rentables à temps de recharge",
    ["ready in %s"] = "prêt dans %s",
    ["Goldmaking"] = "Faire de l'or",
    ["net %s per craft"] = "net %s par craft",
    ["~%d sold per day"] = "~%d vendus par jour",
    ["~%s per day"] = "~%s par jour",
    ["sales volume unknown"] = "volume de ventes inconnu",
    ["craft the %s yourself"] = "fabrique toi-même : %s",
    ["craft the %s yourself (recipe to learn)"] = "fabrique toi-même : %s (recette à apprendre)",
    ["Crafts that earn the most at the auction house, at the pace it buys them (mats bought or crafted, whichever is cheaper; after the cut and deposit)."] = "Les crafts qui rapportent le plus à l'hôtel des ventes, au rythme où il les achète (compos achetés ou fabriqués, le moins cher des deux ; après la commission et le dépôt).",
    ["No auction prices yet: scan the auction house or install TSM or Auctionator."] = "Pas encore de prix de l'hôtel des ventes : scanne l'hôtel des ventes ou installe TSM ou Auctionator.",
    ["stackable"] = "empilable",
    ["one by one"] = "à l'unité",
    ["Repeat goldmakers"] = "Crafts rentables à répéter",
    ["No known recipe makes money at current prices."] = "Aucune recette connue ne rapporte aux prix actuels.",
    ["Recipes worth buying"] = "Recettes à acheter",
    ["recipe %s, paid back in %d crafts"] = "recette %s, remboursée en %d crafts",
    ["What if I learned:"] = "Et si j'apprenais :",
    ["Alternative: %s from the quest %s would save about %s."] = "Alternative : %s, obtenue par la quête %s, ferait économiser environ %s.",
    ["Get a %s"] = "Procure-toi : %s",
    ["Craft it first: %s."] = "Fabrique-le d'abord : %s.",
    ["Sold by trade supplies vendors (%s)."] = "Vendu par les marchands de fournitures d'artisanat (%s).",
    ["Sold by trade supplies vendors."] = "Vendu par les marchands de fournitures d'artisanat.",
    ["Craft at: %s"] = "À fabriquer près de : %s",
    ["Nearest: %s"] = "Le plus proche : %s",
    ["Location not known yet: saved the first time someone crafts there."] = "Emplacement encore inconnu : il est enregistré la première fois que quelqu'un y fabrique.",
    ["Anvil"] = "Enclume",
    ["Forge"] = "Forge",
    ["Loom"] = "Métier à tisser",
    ["Cooking Fire"] = "Feu de cuisson",
    ["Tanning Rack"] = "Râtelier de tannage",
    ["Spinning Wheel"] = "Rouet",
    ["Sewing Machine"] = "Machine à coudre",
    ["Master Forge"] = "Forge de maître",
    ["Alchemy Lab"] = "Laboratoire d'alchimie",
    ["Iron Oven"] = "Four en fer",
    ["Fermenter"] = "Fermenteur",
    ["Black Anvil"] = "Enclume noire",
    ["Black Forge"] = "Forge noire",
    ["With your budget you can reach %d (target %d)."] = "Avec ton budget, tu peux monter jusqu'à %d (cible %d).",
    ["Filtered by the budget: the greyed steps need about %s more."] = "Filtré par le budget : les étapes grisées demandent environ %s de plus.",
    ["Remove budget"] = "Retirer le budget",
    ["Budget (g):"] = "Budget (po) :",
    ["Budget"] = "Budget",
    ["Gold you put into leveling, Enter to apply; empty = no limit. Sales of earlier crafts are reinvested."] = "L'or que tu mets dans la montée, Entrée pour valider ; vide = sans limite. Les ventes des crafts précédents sont réinvesties.",
    ["Enter to apply"] = "Entrée pour valider",
    ["no limit - type gold, Enter to apply"] = "sans limite - tape un montant en po, Entrée pour valider",
    ["Gold needed at the worst moment: %s (sales of earlier crafts reinvested)."] = "Or nécessaire au pire moment : %s (ventes des crafts précédents réinvesties).",
    ["Sell the crafts:"] = "Que faire des crafts :",
    ["%s: %s"] = "%s : %s",
    ["%d at the AH"] = "%d à l'HV",
    ["disenchant %d with %s"] = "désenchanter %d avec %s",
    ["%d to a merchant"] = "%d au marchand",
    ["Buy %s at the auction house (skill %s, %s)"] = "Acheter %s à l'hôtel des ventes (compétence %s, %s)",
    ["Auction house - skill %s - %s"] = "Hôtel des ventes - compétence %s - %s",
    ["Buy recipe: %s"] = "Acheter la recette : %s",
    ["Buy %s from %s (skill %s, %s)"] = "Acheter %s chez %s (compétence %s, %s)",
    ["Vendor: %s - skill %s - %s"] = "Marchand : %s - compétence %s - %s",
    ["price unknown until you visit the vendor"] = "prix inconnu tant que tu n'as pas vu le marchand",
    ["a vendor"] = "un marchand",
    ["Trainer & recipes"] = "Formateur et recettes",
    ["+ Trainer & recipes: %s (in the net). To buy = missing mats (AH + merchant); net = to buy - resale + trainer & recipes."] = "+ Formateur et recettes : %s (dans le net). À acheter = compos manquants (HV + marchand) ; net = à acheter - revente + formateur et recettes.",
    ["(your side only)"] = "(de ton côté seulement)",
    ["Target:"] = "Cible :",
    ["Target skill"] = "Niveau visé",
    ["Type a skill (up to 300) and press Enter. Mouse wheel: +/-5 (Shift: 25)."] = "Tape un niveau (300 max) puis Entrée. Molette : +/-5 (Maj : 25).",
    ["(cap) - click to change, Enter to apply"] = "(max) - clique pour changer, Entrée pour valider",
    ["click to change, Enter to apply"] = "clique pour changer, Entrée pour valider",
    ["Target %d"] = "Viser %d",
    ["Cap"] = "Max",
    ["Level %d needed to learn this rank (now %d)."] = "Niveau %d requis pour apprendre ce rang (actuel : %d).",
    ["Total %d to %d (%s prices)"] = "Total %d à %d (prix %s)",
    ["Total %d to %d: gross %s, to buy %s, resale %s, trainer %s, net %s (%s prices)."] =
      "Total %d à %d : brut %s, à acheter %s, revente %s, formateur %s, net %s (prix %s).",
    ["Gross"] = "Brut",
    ["To buy"] = "À acheter",
    ["Resale"] = "Revente",
    ["Net"] = "Net",
    ["not counted"] = "non compté",
    ["Stops at"] = "S'arrête à",
    ["Other route: trainer not counted."] = "Autre route : formateur non compté.",
    ["> = some prices are unknown: a cost is a minimum, a profit (+<) a maximum."] = "> = certains prix sont inconnus : un coût est un minimum, un profit (+<) un maximum.",
    ["Cheaper on AH: %s (%s vs %s craft)"] = "Moins cher à l'HV : %s (%s contre %s craft)",
    ["Cheaper %d-slot bag: %s (%s vs %s)"] = "Sac %d places moins cher : %s (%s contre %s)",
    ["Solver: %s"] = "Solveur : %s",
    ["Bellman path %s %d->%d: %d steps, ~%d crafts, gross %s, liq %s, net %s"] = "Trajectoire Bellman %s %d->%d : %d étapes, ~%d crafts, brut %s, liq %s, net %s",
    [" [AH %s / DE %s / vendor %s]"] = " [HV %s / DE %s / marchand %s]",
    ["Simple payback (gold only, no time) %s: +%s/cast (~%s/day) = %.1f days"] = "Retour simple (or seul, sans temps) %s : +%s/craft (~%s/jour) = %.1f jours",
    ["Usage: /cc dag <spellID> [qty]"] = "Usage : /cc dag <spellID> [qté]",
    ["Solver: no price data for %s"] = "Solveur : aucune donnée de prix pour %s",
    ["DAG %dx %s: cost %s, rev %s, net %s (cap %d)"] = "DAG %dx %s : coût %s, rev %s, net %s (cap %d)",
    ["Optimal batch %s: q*=%d, net %s (cap %d, stop: %s)"] = "Lot optimal %s : q*=%d, net %s (cap %d, arrêt : %s)",
    ["Cooldown portfolio: %d ready (%s), %d within 2h, ~%s/day total"] = "Portefeuille cooldowns : %d prêts (%s), %d sous 2h, ~%s/jour total",
    ["ready in %d min"] = "prêt dans %d min",
    ["Simple payback (gold only, no time) %s (1->%d): %s / %s/day = %.1f days"] = "Retour simple (or seul, sans temps) %s (1->%d) : %s / %s/jour = %.1f jours",
    [" | Time-adj (@%dg/h): swap %.1fd, fresh L35 %.0fd (skip fresh alt for 1 line)"] = " | Temps inclus (@%dpo/h) : swap %.1fj, nouvel alt N35 %.0fj (ne pas monter un alt pour 1 ligne)",
    ["Cooldown ready soon: %s"] = "Temps de recharge bientôt prêt : %s",
    ["on %s (%d min)"] = "sur %s (%d min)",
    ["optimal batch q*=%d"] = "lot optimal q*=%d",
    [" [AH %s / DE %s / vendor %s]"] = " [HV %s / DE %s / marchand %s]",
    ["Simple payback (gold only, no time) %s: +%s/cast (~%s/day) = %.1f days"] = "Retour simple (or seul, sans temps) %s : +%s/craft (~%s/jour) = %.1f jours",
    [" | Time-adj (@%dg/h): swap %.1fd, fresh L35 %.0fd (skip fresh alt for 1 line)"] = " | Temps inclus (@%dg/h) : swap %.1fj, nouvel alt N35 %.0fj (ne pas monter un alt neuf pour 1 métier)",
    ["Simple payback (gold only, no time) %s (1->%d): %s / %s/day = %.1f days"] = "Retour simple (or seul, sans temps) %s (1->%d) : %s / %s/jour = %.1f jours",
    ["Auto-price: ON"] = "Auto-prix : ON",
    ["Auto-price: OFF"] = "Auto-prix : OFF",
    ["Paused (AH throttled)"] = "En pause (HV limité)",
    ["For you"] = "Pour toi",
    ["Buy for %s"] = "Acheter pour %s",
    ["Zone Radar: %s"] = "Radar de zone : %s",
    ["Local vendors, rare drops, and patterns for you or your group (toggle in Options)."] = "Vendeurs locaux, mobs rares et patrons pour toi ou ton groupe (activable dans Options).",
    ["Zone Radar: popups when entering a zone with local vendors, rare drops, or patterns for you/friends."] = "Radar de zone : alertes en entrant dans une zone avec un vendeur, mob rare ou patron pour toi/tes amis.",
    ["Show Zone Radar (alerts & panel for local vendors, rare drops, and patterns)."] = "Afficher le Radar de zone (alertes et panneau pour vendeurs, mobs rares et patrons locaux).",
    ["Zone Radar: include friends' vendor buys & drops (skips idle Cooking/First Aid)."] = "Radar de zone : inclure les achats/drops pour les amis (ignore Cuisine/Secourisme non montés).",
    ["Background price check: %d/%d"] = "Vérification des prix en arrière-plan : %d/%d",
    ["Background AH auto-pricing: ON"] = "Auto-tarification HV en arrière-plan : ON",
    ["Background AH auto-pricing: OFF"] = "Auto-tarification HV en arrière-plan : OFF",
    ["Auto-price unpriced/stale AH items in background"] = "Vérifier automatiquement les prix HV manquants/anciens en arrière-plan",
    ["Automatically checks unpriced/stale AH items while the Auction House is open (yields when you click or search)."] = "Vérifie automatiquement les objets HV sans prix ou anciens pendant que l'HV est ouvert (se met en pause dès que tu cliques ou recherches).",
    ["Est. sales/day: %s (LIFO rule, validated on stacks)"] = "Ventes est./jour : %s (règle LIFO, validée sur piles)",
    ["Offer 97% AH C.O.D. on missing mats"] = "Proposer un contre-remboursement à 97% HV sur les mats manquants",
    ["Group C.O.D. Bid"] = "Offre C.O.D. du groupe",
    ["Group C.O.D. Bid: %s @ 97%% AH"] = "Offre C.O.D. du groupe : %s @ 97%% HV",
    ["Group C.O.D. Bid: %s @ 97%% AH (%s/u, x%d)"] = "Offre C.O.D. du groupe : %s @ 97%% HV (%s/u, x%d)",
    ["97%% AH C.O.D.: %s/u"] = "C.O.D. 97%% HV : %s/u",
    ["Prepare C.O.D."] = "Préparer C.O.D.",
    ["Prepare C.O.D. (%s)"] = "Préparer C.O.D. (%s)",
    ["Fills recipient, attachments and C.O.D. copper (you click Send)."] = "Remplit le destinataire, les pièces jointes et le montant C.O.D. (tu cliques sur Envoyer).",
    ["C.O.D. mail prepared for %s (%s): verify and click Send."] = "Courrier C.O.D. préparé pour %s (%s) : vérifie puis clique sur Envoyer.",
    ["Group Barter Cycles (0% tax)"] = "Cycles de troc du groupe (0% taxe)",
    ["Value-balanced 2-4 player material swaps (+/-15%, 0g gold required)."] = "Échanges de matériaux équilibrés entre 2 à 4 joueurs (+/-15%, 0 po requis).",
    ["Prepare Mail"] = "Préparer courrier",
    ["No outgoing leg for your current character in this barter cycle."] = "Aucun envoi sortant pour ton personnage actuel dans ce cycle de troc.",
    ["Share anonymous recipe & price sketches in party/guild"] = "Partager des résumés anonymes de recettes et prix en groupe/guilde",
    ["need %s"] = "besoin : %s",
    ["Need %s"] = "Besoin : %s",
    ["Single-use deployable (in bags)"] = "Station déployable à usage unique (dans les sacs)",
    ["Single-use deployable (not in bags)"] = "Station déployable à usage unique (absente des sacs)",
    ["Single-use deployable (~%s, not in bags)"] = "Station déployable à usage unique (~%s, absente des sacs)",
    ["%s is a single-use deployable station (no fixed map spot)."] = "%s est une station déployable à usage unique (aucun emplacement fixe sur la carte).",
}
ns.Translations = translations

local t = translations[GetLocale and GetLocale() or "enUS"]
if t then
  for k, v in pairs(t) do rawset(L, k, v) end
end

-- "%d member(s)": picks the singular or plural key.
function ns.Plural(n, one, many)
  return (n == 1 and L[one] or L[many]):format(n)
end
