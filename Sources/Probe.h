int harnesser_probe(const char *binary, const char *home, const char *input, const char *output, const char *error);

char *harnesser_native_probe(const char *home);
void harnesser_native_free(char *value);
char *harnesser_account_probe(const char *home, const char *run_id, void (*callback)(const char *, const char *));

char *harnesser_chat(const char *home, const char *run_id, const char *input, void (*callback)(const char *, const char *));

void harnesser_tool_reply(const char *run_id, const char *call_id, const char *result);
void harnesser_cancel(const char *run_id);

char *harnesser_code_mode_probe(unsigned int scenario);

char *harnesser_account_state(const char *home, _Bool logout);
