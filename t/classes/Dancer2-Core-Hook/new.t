use strict;
use warnings;
use Test::More tests => 17;
use Test::Fatal;

use_ok('Dancer2::Core::Hook');

like(
    exception { Dancer2::Core::Hook->new( name => 'myname' ) },
    qr/^Missing required arguments: code/,
    'Must provide code attribute',
);

like(
    exception { Dancer2::Core::Hook->new( code => sub {1} ) },
    qr/^Missing required arguments: name/,
    'Must provide name attribute',
);

is(
    exception {
        Dancer2::Core::Hook->new( name => 'myname', code => sub {1} )
    },
    undef,
    'Can create hook with name and code',
);

{
    my $hook = Dancer2::Core::Hook->new(
        name => 'before_template',
        code => sub {
            my $input = shift;
            ::is( $input, 'input', 'Correct input for hook' );
            return 'output';
        },
    );

    isa_ok( $hook, 'Dancer2::Core::Hook' );
    can_ok( $hook, qw<name code> );

    is(
        $hook->name,
        'before_template_render',
        'before_template becomes before_template_render',
    );

    isa_ok( $hook->code, 'CODE' );

    is(
        $hook->code->('input'),
        'output',
        'Hook returned proper output',
    );
}

{
    my $hook = Dancer2::Core::Hook->new(
        name => 'CrashingHook',
        code => sub { die 'dying' },
    );

    isa_ok( $hook, 'Dancer2::Core::Hook' );

    like(
        exception { $hook->code->() },
        qr/^Hook error: dying/,
        'Hook crashing caught',
    );
}

{
    my $die_line;
    my $hook = Dancer2::Core::Hook->new(
        name => 'CrashingHook',
        code => sub { $die_line = __LINE__; die 'dying' },
    );

    my $call_line = __LINE__; my $error = exception { $hook->code->() };
    my $file = __FILE__;
    is(
        $error,
        "Hook error: dying at $file line $die_line.\n"
          . " at $file line $call_line.\n",
        'Hook error message, with the location of the die and of the caller',
    );
}

{
    package My::HookException;
    use overload '""' => sub {'hook exception'}, fallback => 1;
}

{
    my $hook = Dancer2::Core::Hook->new(
        name => 'CrashingHook',
        code => sub { die bless {}, 'My::HookException' },
    );

    my $error = exception { $hook->code->() };
    is( ref $error, '', 'An exception object is turned into a string' );
    like( $error, qr/^Hook error: hook exception at /,
        'holding the stringified object' );
}

{
    package My::FalseHookException;
    use overload 'bool' => sub {0}, '""' => sub {'false'}, fallback => 1;
}

{
    my $hook = Dancer2::Core::Hook->new(
        name => 'FalseHook',
        code => sub { die bless {}, 'My::FalseHookException' },
    );

    my $result;
    is(
        exception { $result = $hook->code->() },
        undef,
        'An exception that is false is not rethrown',
    );
    is( $result, undef, 'and the hook returns undef' );
}
