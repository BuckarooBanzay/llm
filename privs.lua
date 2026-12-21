core.register_privilege("llm", {
	description = "Can use the /llm chat assistant and its world tools",
	give_to_singleplayer = true,
	give_to_admin = true,
})

core.register_privilege("llm_skills", {
	description = "Can write, change and delete the shared LLM skills that every player's chats can use",
	give_to_singleplayer = true,
	give_to_admin = true,
})
