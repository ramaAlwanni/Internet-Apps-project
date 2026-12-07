<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    public function up(): void
    {
        Schema::create('sent_order_emails', function (Blueprint $table) {
            $table->id();

            $table->unsignedBigInteger('order_id')->unique();

            $table->string('status', 16)->default('sending');

            $table->timestamp('claimed_at')->nullable();
            $table->timestamp('sent_at')->nullable();

            $table->timestamps();
        });
    }

    public function down(): void
    {
        Schema::dropIfExists('sent_order_emails');
    }
};