#include <json-c/json.h>
#include <stdio.h>

int main(void) {
    struct json_object *root = json_object_from_fd(0);
    if (!root) return 1;
    int failed = puts(json_object_to_json_string_ext(root, JSON_C_TO_STRING_PLAIN)) < 0;
    json_object_put(root);
    return failed;
}
