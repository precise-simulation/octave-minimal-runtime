#include <ctype.h>
#include <errno.h>
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define FRAME_CAPACITY 256
#define FRAME_PAYLOAD_LIMIT 254
#define MAX_ARRAY_ELEMENTS 8

static void
reply_error (int request_id, const char *code)
{
  printf ("ERR %d %s\n", request_id, code);
  fflush (stdout);
}

static int
read_frame (char *frame, size_t capacity)
{
  size_t length = 0;
  int overflow = 0;
  int contains_nul = 0;
  int ch;

  while ((ch = fgetc (stdin)) != EOF)
    {
      if (ch == '\n')
        {
          if (overflow)
            {
              reply_error (0, "FRAME_TOO_LARGE");
              return 2;
            }
          if (contains_nul)
            {
              reply_error (0, "BAD_FRAME");
              return 2;
            }

          if (length && frame[length - 1] == '\r')
            --length;
          if (length > FRAME_PAYLOAD_LIMIT)
            {
              reply_error (0, "FRAME_TOO_LARGE");
              return 2;
            }
          for (size_t i = 0; i < length; ++i)
            if (frame[i] == '\r')
              {
                reply_error (0, "BAD_FRAME");
                return 2;
              }
          frame[length] = '\0';
          return 1;
        }

      if (ch == 0)
        {
          contains_nul = 1;
          continue;
        }
      if (length < FRAME_PAYLOAD_LIMIT + 1 && length + 1 < capacity)
        frame[length++] = (char) ch;
      else
        overflow = 1;
    }

  if (overflow)
    reply_error (0, "FRAME_TOO_LARGE");
  else if (contains_nul)
    reply_error (0, "BAD_FRAME");
  else if (length)
    reply_error (0, "UNTERMINATED_FRAME");
  return 0;
}

static char *
next_token (char **cursor)
{
  while (**cursor && isspace ((unsigned char) **cursor))
    ++*cursor;
  if (! **cursor)
    return NULL;

  char *token = *cursor;
  while (**cursor && ! isspace ((unsigned char) **cursor))
    ++*cursor;
  if (**cursor)
    {
      **cursor = '\0';
      ++*cursor;
    }
  return token;
}

static int
parse_long_token (const char *token, long *value)
{
  errno = 0;
  char *end = NULL;
  long parsed = strtol (token, &end, 10);
  if (errno == ERANGE || end == token || ! end || *end)
    return -1;
  *value = parsed;
  return 0;
}

static int
parse_double_token (const char *token, double *value)
{
  char *end = NULL;
  double parsed = strtod (token, &end);
  if (end == token || ! end || *end || ! isfinite (parsed))
    return -1;
  *value = parsed;
  return 0;
}

static int
parse_real_array (char **cursor, double *values, long *count,
                  const char **error_code)
{
  char *token = next_token (cursor);
  if (! token || parse_long_token (token, count) || *count < 1)
    {
      *error_code = "BAD_ARRAY_LENGTH";
      return -1;
    }
  if (*count > MAX_ARRAY_ELEMENTS)
    {
      *error_code = "ARRAY_TOO_LARGE";
      return -1;
    }

  int valid = 1;
  for (long i = 0; i < *count; ++i)
    {
      token = next_token (cursor);
      if (! token || parse_double_token (token, &values[i]))
        {
          valid = 0;
          break;
        }
    }
  if (! valid || next_token (cursor))
    {
      *error_code = "BAD_ARRAY_FRAME";
      return -1;
    }
  return 0;
}

int
main (int argc, char **argv)
{
  if (argc != 2 || strcmp (argv[1], "--rpc-worker"))
    return 64;

  char frame[FRAME_CAPACITY];
  puts ("READY 1");
  fflush (stdout);

  for (;;)
    {
      int frame_status = read_frame (frame, sizeof (frame));
      if (frame_status == 0)
        return 3;
      if (frame_status == 2)
        continue;
      if (! strcmp (frame, "EXIT 0"))
        {
          puts ("BYE 0");
          fflush (stdout);
          return 0;
        }

      char *cursor = frame;
      char *token = next_token (&cursor);
      if (! token || strcmp (token, "REQ"))
        {
          reply_error (0, "BAD_FRAME");
          continue;
        }

      token = next_token (&cursor);
      long parsed_id = 0;
      if (! token || parse_long_token (token, &parsed_id)
          || parsed_id < 1 || parsed_id > INT_MAX)
        {
          reply_error (0, "BAD_REQUEST_ID");
          continue;
        }
      int request_id = (int) parsed_id;

      char *operation = next_token (&cursor);
      if (! operation || strlen (operation) > 31)
        {
          reply_error (request_id, "BAD_OPERATION");
          continue;
        }

      if (! strcmp (operation, "TEST_OVERSIZED_FRAME"))
        {
          token = next_token (&cursor);
          if (! token || next_token (&cursor))
            {
              reply_error (request_id, "BAD_FRAME");
              continue;
            }
          printf ("RES %d ", request_id);
          for (int i = 0; i < 300; ++i)
            putchar ('x');
          putchar ('\n');
          fflush (stdout);
          continue;
        }

      if (! strcmp (operation, "TEST_EMBEDDED_CR"))
        {
          token = next_token (&cursor);
          if (! token || next_token (&cursor))
            {
              reply_error (request_id, "BAD_FRAME");
              continue;
            }
          printf ("RES %d 42\rJUNK\n", request_id);
          fflush (stdout);
          continue;
        }

      if (! strcmp (operation, "TEST_CRLF_RESPONSE"))
        {
          token = next_token (&cursor);
          if (! token || next_token (&cursor))
            {
              reply_error (request_id, "BAD_FRAME");
              continue;
            }
          printf ("RES %d 42\r\n", request_id);
          fflush (stdout);
          continue;
        }

      if (! strcmp (operation, "TEST_EMBEDDED_NUL"))
        {
          token = next_token (&cursor);
          if (! token || next_token (&cursor))
            {
              reply_error (request_id, "BAD_FRAME");
              continue;
            }
          printf ("RES %d 42", request_id);
          putchar (0);
          puts ("JUNK");
          fflush (stdout);
          continue;
        }

      if (! strcmp (operation, "TEST_EXIT_BEFORE_RESPONSE"))
        {
          token = next_token (&cursor);
          if (! token || next_token (&cursor))
            {
              reply_error (request_id, "BAD_FRAME");
              continue;
            }
          return 17;
        }

      if (! strcmp (operation, "TEST_BAD_ARRAY_RESPONSE"))
        {
          if (! next_token (&cursor))
            {
              reply_error (request_id, "BAD_FRAME");
              continue;
            }
          while (next_token (&cursor))
            ;
          printf ("RES %d 2 42 43 JUNK\n", request_id);
          fflush (stdout);
          continue;
        }

      if (! strcmp (operation, "ADD_ONE_ARRAY")
          || ! strcmp (operation, "MATRIX_SQUARE_2X2"))
        {
          long count = 0;
          double values[MAX_ARRAY_ELEMENTS];
          const char *error_code = NULL;
          if (parse_real_array (&cursor, values, &count, &error_code))
            {
              reply_error (request_id, error_code);
              continue;
            }

          int valid = 1;
          if (! strcmp (operation, "ADD_ONE_ARRAY"))
            {
              for (long i = 0; i < count; ++i)
                values[i] += 1.0;
            }
          else
            {
              if (count != 4)
                {
                  reply_error (request_id, "BAD_MATRIX_SHAPE");
                  continue;
                }

              /* Octave sends column-major values [a, c, b, d] for [a, b; c, d]. */
              double a = values[0];
              double c = values[1];
              double b = values[2];
              double d = values[3];
              values[0] = a * a + b * c;
              values[1] = c * a + d * c;
              values[2] = a * b + b * d;
              values[3] = c * b + d * d;
            }

          for (long i = 0; i < count; ++i)
            if (! isfinite (values[i]))
              {
                valid = 0;
                break;
              }
          if (! valid)
            {
              reply_error (request_id, "RESULT_OUT_OF_RANGE");
              continue;
            }

          printf ("RES %d %ld", request_id, count);
          for (long i = 0; i < count; ++i)
            printf (" %.17g", values[i]);
          putchar ('\n');
          fflush (stdout);
          continue;
        }

      int add_one = ! strcmp (operation, "ADD_ONE");
      int identity = ! strcmp (operation, "IDENTITY");
      if (! add_one && ! identity)
        {
          reply_error (request_id, "UNKNOWN_OPERATION");
          continue;
        }

      token = next_token (&cursor);
      double value = 0;
      if (! token || parse_double_token (token, &value)
          || next_token (&cursor))
        {
          reply_error (request_id, "BAD_VALUE");
          continue;
        }

      double result = add_one ? value + 1.0 : value;
      if (! isfinite (result))
        {
          reply_error (request_id, "RESULT_OUT_OF_RANGE");
          continue;
        }

      printf ("RES %d %.17g\n", request_id, result);
      fflush (stdout);
    }

  return 3;
}
