"""Eight concurrent planning tracks; never authorizes deployment or executes model output."""
PHASES = (
    (1, "AI engineering foundation", ("cloud", "quality", "security"), "Maintain six-agent qualification and scoped audit"),
    (2, "Autonomous software engineering", ("software", "quality", "security"), "Reproduce failures and propose independently tested repairs"),
    (3, "Cloud infrastructure intelligence", ("cloud", "finance", "security"), "Qualify isolated database, backup, recovery and failover"),
    (4, "24/7 monitoring and reporting", ("cloud", "quality", "finance"), "Qualify incident alerts and CEO reporting without paid scheduling"),
    (5, "RUVO Order app", ("software", "quality", "security"), "Qualify OTP, menu, checkout and customer tracking"),
    (6, "RUVO Rider app", ("software", "quality", "innovation"), "Qualify availability, acceptance, delivery and earnings"),
    (7, "CEO AI Command Center", ("software", "innovation", "finance"), "Produce evidence-linked progress and prioritization reports"),
    (8, "Release and expansion", ("quality", "security", "finance", "innovation"), "Prepare release evidence and market research; no release before approval"),
)

def tracks_for(role):
    return [{"phase": number, "objective": objective}
            for number, _, roles, objective in PHASES if role in roles]

def phase_register():
    return [{"phase": number, "name": name, "roles": list(roles),
             "objective": objective, "execution": "advisory workstream",
             "completion": "requires independent evidence",
             "production_authorized": False}
            for number, name, roles, objective in PHASES]
